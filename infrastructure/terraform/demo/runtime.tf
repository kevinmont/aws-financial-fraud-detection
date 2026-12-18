resource "aws_cloudwatch_log_group" "runtime" {
  for_each          = local.runtime_functions
  name              = "/aws/lambda/${each.value}"
  retention_in_days = 7
}

resource "aws_iam_role" "runtime" {
  for_each             = local.runtime_functions
  name                 = each.value
  permissions_boundary = local.runtime_boundary
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "runtime_observability" {
  for_each = local.runtime_functions
  role     = aws_iam_role.runtime[each.key].id
  name     = "observability"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.runtime[each.key].arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets", "xray:GetSamplingStatisticSummaries"]
        Resource = "*"
      },
      {
        Effect    = "Allow"
        Action    = "cloudwatch:PutMetricData"
        Resource  = "*"
        Condition = { StringEquals = { "cloudwatch:namespace" = "FraudDemo" } }
      }
    ]
  })
}

resource "aws_iam_role_policy" "java" {
  role = aws_iam_role.runtime["java"].id
  name = "transaction-table-and-cursor"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"]
        Resource = module.transactions.arn
      },
      {
        Effect   = "Allow"
        Action   = "dynamodb:Query"
        Resource = ["${module.transactions.arn}/index/GSI1", "${module.transactions.arn}/index/GSI2"]
      },
      {
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = aws_ssm_parameter.cursor.arn
      },
      {
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = "arn:aws:kms:${local.region}:${var.aws_account_id}:key/*"
        Condition = {
          StringEquals = { "kms:ViaService" = "ssm.${local.region}.amazonaws.com", "kms:EncryptionContext:PARAMETER_ARN" = aws_ssm_parameter.cursor.arn }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "worker" {
  role = aws_iam_role.runtime["python"].id
  name = "fraud-work-and-decisions"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:Query", "dynamodb:PutItem", "dynamodb:UpdateItem"]
        Resource = module.transactions.arn
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.work.arn
      }
    ]
  })
}

resource "aws_lambda_function" "java" {
  function_name                  = local.runtime_functions.java
  role                           = aws_iam_role.runtime["java"].arn
  runtime                        = "java25"
  handler                        = "dev.fraud.transaction.adapter.in.lambda.TransactionHandler::handleRequest"
  architectures                  = ["x86_64"]
  filename                       = local.java_zip
  source_code_hash               = try(filebase64sha256(local.java_zip), null)
  memory_size                    = 1024
  timeout                        = 15
  reserved_concurrent_executions = var.use_reserved_concurrency ? 10 : -1
  layers                         = ["arn:aws:lambda:us-east-1:615299751070:layer:AWSOpenTelemetryDistroJava:20"]

  tracing_config { mode = "Active" }

  environment {
    variables = {
      TABLE_NAME                           = module.transactions.name
      COGNITO_ISSUER                       = local.cognito_issuer
      CURSOR_KEY_PARAMETER                 = aws_ssm_parameter.cursor.name
      CURSOR_KEY_VERSION                   = tostring(var.cursor_key_version)
      AWS_LAMBDA_EXEC_WRAPPER              = "/opt/otel-instrument"
      OTEL_AWS_APPLICATION_SIGNALS_ENABLED = "false"
      OTEL_SERVICE_NAME                    = local.runtime_functions.java
      OTEL_TRACES_SAMPLER                  = "parentbased_traceidratio"
      OTEL_TRACES_SAMPLER_ARG              = "0.1"
    }
  }

  lifecycle {
    precondition {
      condition     = fileexists(local.java_zip)
      error_message = "Build the Java Lambda ZIP with make package before planning deployment."
    }
  }

  depends_on = [aws_iam_role_policy.java, aws_iam_role_policy.runtime_observability]
}

resource "aws_lambda_function" "worker" {
  function_name                  = local.runtime_functions.python
  role                           = aws_iam_role.runtime["python"].arn
  runtime                        = "python3.12"
  handler                        = "fraud_engine.lambda_handler.handler"
  architectures                  = ["x86_64"]
  filename                       = local.worker_zip
  source_code_hash               = try(filebase64sha256(local.worker_zip), null)
  memory_size                    = 512
  timeout                        = 10
  reserved_concurrent_executions = var.use_reserved_concurrency ? 4 : -1
  layers                         = ["arn:aws:lambda:us-east-1:615299751070:layer:AWSOpenTelemetryDistroPython:35"]

  tracing_config { mode = "Active" }

  environment {
    variables = {
      TABLE_NAME                           = module.transactions.name
      AWS_LAMBDA_EXEC_WRAPPER              = "/opt/otel-instrument"
      OTEL_AWS_APPLICATION_SIGNALS_ENABLED = "false"
      OTEL_SERVICE_NAME                    = local.runtime_functions.python
      OTEL_TRACES_SAMPLER                  = "parentbased_traceidratio"
      OTEL_TRACES_SAMPLER_ARG              = "0.1"
    }
  }

  lifecycle {
    precondition {
      condition     = fileexists(local.worker_zip)
      error_message = "Build the Python Lambda ZIP with make package before planning deployment."
    }
  }

  depends_on = [aws_iam_role_policy.worker, aws_iam_role_policy.runtime_observability]
}

resource "aws_lambda_event_source_mapping" "worker" {
  function_name           = aws_lambda_function.worker.arn
  event_source_arn        = aws_sqs_queue.work.arn
  batch_size              = 10
  function_response_types = ["ReportBatchItemFailures"]

  scaling_config {
    maximum_concurrency = var.use_reserved_concurrency ? 4 : 2
  }

  depends_on = [aws_iam_role_policy.worker]
}
