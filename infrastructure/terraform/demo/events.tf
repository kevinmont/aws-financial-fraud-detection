locals {
  pipe_dead_letter_queues = {
    ingest = "ingest-pipe-dlq"
    alert  = "alert-pipe-dlq"
  }
  queues = merge(
    {
      work            = aws_sqs_queue.work
      work_dlq        = aws_sqs_queue.work_dlq
      ingest_pipe_dlq = aws_sqs_queue.pipe_dlq["ingest"]
      alert_pipe_dlq  = aws_sqs_queue.pipe_dlq["alert"]
      alert_rule_dlq  = aws_sqs_queue.rule_dlq
    },
    var.enable_alert_capture ? { alert_capture = aws_sqs_queue.capture[0] } : {}
  )
  bus_arn = "arn:aws:events:${local.region}:${var.aws_account_id}:event-bus/default"
  pipe_names = {
    ingest = "${var.name_prefix}-work"
    alert  = "${var.name_prefix}-alert"
  }
  pipe_filters = {
    ingest = {
      eventName = ["INSERT"]
      dynamodb  = { NewImage = { entityType = { S = ["TX"] } } }
    }
    alert = {
      eventName = ["INSERT"]
      dynamodb = {
        NewImage = {
          entityType = { S = ["DECISION"] }
          outcome    = { S = ["REVIEW", "REJECTED"] }
        }
      }
    }
  }
  pipe_target_arns = {
    ingest = aws_sqs_queue.work.arn
    alert  = local.bus_arn
  }
  pipe_destination_permissions = {
    ingest = "sqs:SendMessage"
    alert  = "events:PutEvents"
  }
  pipe_templates = {
    ingest = <<-JSON
      {"schemaVersion":1,"eventType":"TransactionCreated",
       "eventId":"<$.dynamodb.NewImage.eventId.S>","transactionId":"<$.dynamodb.NewImage.transactionId.S>",
       "occurredAt":"<$.dynamodb.NewImage.submittedAt.S>","correlationId":"<$.dynamodb.NewImage.correlationId.S>",
       "traceparent":"<$.dynamodb.NewImage.traceparent.S>"}
    JSON
    alert  = <<-JSON
      {"schemaVersion":1,"eventType":"FraudAlert",
       "eventId":"<$.dynamodb.NewImage.eventId.S>","transactionId":"<$.dynamodb.NewImage.transactionId.S>",
       "occurredAt":"<$.dynamodb.NewImage.evaluatedAt.S>","correlationId":"<$.dynamodb.NewImage.correlationId.S>",
       "traceparent":"<$.dynamodb.NewImage.traceparent.S>","decisionId":"<$.dynamodb.NewImage.decisionId.S>",
       "outcome":"<$.dynamodb.NewImage.outcome.S>","ruleVersion":"<$.dynamodb.NewImage.ruleVersion.S>"}
    JSON
  }
}

resource "aws_sqs_queue" "work_dlq" {
  name                      = "${var.name_prefix}-work-dlq"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "work" {
  name                       = "${var.name_prefix}-work"
  visibility_timeout_seconds = 65
  receive_wait_time_seconds  = 20
  message_retention_seconds  = 345600
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.work_dlq.arn
    maxReceiveCount     = 5
  })
}

resource "aws_sqs_queue_redrive_allow_policy" "work_dlq" {
  queue_url = aws_sqs_queue.work_dlq.url
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.work.arn]
  })
}

resource "aws_sqs_queue" "pipe_dlq" {
  for_each                  = local.pipe_dead_letter_queues
  name                      = "${var.name_prefix}-${each.value}"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "rule_dlq" {
  name                      = "${var.name_prefix}-alert-rule-dlq"
  message_retention_seconds = 1209600
  kms_master_key_id         = aws_kms_key.alerts.arn
}

resource "aws_sqs_queue" "capture" {
  count                     = var.enable_alert_capture ? 1 : 0
  name                      = "${var.name_prefix}-alert-capture"
  message_retention_seconds = 86400
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue_policy" "tls" {
  for_each  = toset(["work", "work_dlq", "ingest_pipe_dlq", "alert_pipe_dlq", "alert_rule_dlq"])
  queue_url = local.queues[each.key].url
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid       = "RequireTLS"
        Effect    = "Deny"
        Principal = "*"
        Action    = "sqs:*"
        Resource  = local.queues[each.key].arn
        Condition = { Bool = { "aws:SecureTransport" = "false", "aws:PrincipalIsAWSService" = "false" } }
      }
      ], each.key == "alert_rule_dlq" ? [
      {
        Sid       = "AllowRuleDLQ"
        Effect    = "Allow"
        Principal = { Service = "events.amazonaws.com" }
        Action    = "sqs:SendMessage"
        Resource  = aws_sqs_queue.rule_dlq.arn
        Condition = { ArnEquals = { "aws:SourceArn" = aws_cloudwatch_event_rule.alerts.arn } }
      }
    ] : [])
  })
}

resource "aws_iam_role" "pipe" {
  for_each             = local.pipe_names
  name                 = "${each.value}-pipe"
  permissions_boundary = local.runtime_boundary
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pipes.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.aws_account_id }
        ArnEquals    = { "aws:SourceArn" = "arn:aws:pipes:${local.region}:${var.aws_account_id}:pipe/${each.value}" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "pipe" {
  for_each = local.pipe_names
  role     = aws_iam_role.pipe[each.key].id
  name     = "source-and-delivery"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator", "dynamodb:ListStreams"]
        Resource = module.transactions.stream_arn
      },
      {
        Effect   = "Allow"
        Action   = local.pipe_destination_permissions[each.key]
        Resource = local.pipe_target_arns[each.key]
      },
      {
        Effect   = "Allow"
        Action   = "sqs:SendMessage"
        Resource = aws_sqs_queue.pipe_dlq[each.key].arn
      }
    ]
  })
}

resource "aws_pipes_pipe" "transaction" {
  for_each      = local.pipe_names
  name          = each.value
  role_arn      = aws_iam_role.pipe[each.key].arn
  source        = module.transactions.stream_arn
  target        = local.pipe_target_arns[each.key]
  desired_state = "RUNNING"

  source_parameters {
    dynamodb_stream_parameters {
      starting_position                  = "TRIM_HORIZON"
      batch_size                         = 10
      maximum_batching_window_in_seconds = 0
      maximum_record_age_in_seconds      = 21600
      maximum_retry_attempts             = 10
      on_partial_batch_item_failure      = "AUTOMATIC_BISECT"
      parallelization_factor             = 1

      dead_letter_config { arn = aws_sqs_queue.pipe_dlq[each.key].arn }
    }

    filter_criteria {
      filter { pattern = jsonencode(local.pipe_filters[each.key]) }
    }
  }

  target_parameters {
    input_template = trimspace(local.pipe_templates[each.key])

    dynamic "eventbridge_event_bus_parameters" {
      for_each = each.key == "alert" ? [1] : []
      content {
        source      = local.alert_source
        detail_type = local.alert_type
      }
    }
  }

  depends_on = [aws_iam_role_policy.pipe, aws_cloudwatch_event_target.sns]
}

resource "aws_kms_key" "alerts" {
  description             = "Encrypt the fraud alert SNS topic and EventBridge rule target DLQ"
  deletion_window_in_days = 7
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowAccountToDelegateKeyUsage"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${var.aws_account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "EncryptEventBridgeRuleDLQ"
        Effect    = "Allow"
        Principal = { Service = "events.amazonaws.com" }
        Action    = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource  = "*"
        Condition = {
          StringEquals = {
            "kms:EncryptionContext:aws:sqs:queuearn" = "arn:aws:sqs:${local.region}:${var.aws_account_id}:${var.name_prefix}-alert-rule-dlq"
          }
        }
      }
    ]
  })
}

resource "aws_kms_alias" "alerts" {
  name          = "alias/${var.name_prefix}-alerts"
  target_key_id = aws_kms_key.alerts.id
}

resource "aws_sns_topic" "alerts" {
  name              = "${var.name_prefix}-alerts"
  kms_master_key_id = aws_kms_key.alerts.arn
}

resource "aws_cloudwatch_event_rule" "alerts" {
  name = "${var.name_prefix}-fraud-alerts"
  event_pattern = jsonencode({
    source        = [local.alert_source]
    "detail-type" = [local.alert_type]
    detail        = { schemaVersion = [1] }
  })
}

resource "aws_iam_role" "alert_delivery" {
  name                 = "${var.name_prefix}-alert-delivery"
  permissions_boundary = local.runtime_boundary
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.aws_account_id }
        ArnEquals    = { "aws:SourceArn" = aws_cloudwatch_event_rule.alerts.arn }
      }
    }]
  })
}

resource "aws_iam_role_policy" "alert_delivery" {
  role = aws_iam_role.alert_delivery.id
  name = "publish-fraud-alert"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = aws_sns_topic.alerts.arn
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = aws_kms_key.alerts.arn
        Condition = {
          StringEquals = { "kms:EncryptionContext:aws:sns:topicArn" = aws_sns_topic.alerts.arn }
        }
      }
    ]
  })
}

resource "aws_cloudwatch_event_target" "sns" {
  rule      = aws_cloudwatch_event_rule.alerts.name
  target_id = "fraud-alerts"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.alert_delivery.arn

  retry_policy {
    maximum_event_age_in_seconds = 3600
    maximum_retry_attempts       = 10
  }

  dead_letter_config { arn = aws_sqs_queue.rule_dlq.arn }

  depends_on = [aws_iam_role_policy.alert_delivery, aws_sqs_queue_policy.tls["alert_rule_dlq"], aws_sns_topic_policy.alerts]
}

resource "aws_sns_topic_policy" "alerts" {
  arn = aws_sns_topic.alerts.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowScopedAlertRole"
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.alert_delivery.arn }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.alerts.arn
      },
      {
        Sid       = "RequireTLS"
        Effect    = "Deny"
        Principal = "*"
        # SNS topic policies accept individual topic actions, not the service wildcard.
        Action = [
          "sns:AddPermission", "sns:DeleteTopic", "sns:GetDataProtectionPolicy", "sns:GetTopicAttributes",
          "sns:ListSubscriptionsByTopic", "sns:ListTagsForResource", "sns:Publish", "sns:PutDataProtectionPolicy",
          "sns:RemovePermission", "sns:SetTopicAttributes", "sns:Subscribe"
        ]
        Resource  = aws_sns_topic.alerts.arn
        Condition = { Bool = { "aws:SecureTransport" = "false", "aws:PrincipalIsAWSService" = "false" } }
      }
    ]
  })
}

resource "aws_sqs_queue_policy" "capture" {
  count     = var.enable_alert_capture ? 1 : 0
  queue_url = aws_sqs_queue.capture[0].url
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowProjectSNS"
        Effect    = "Allow"
        Principal = { Service = "sns.amazonaws.com" }
        Action    = "sqs:SendMessage"
        Resource  = aws_sqs_queue.capture[0].arn
        Condition = { ArnEquals = { "aws:SourceArn" = aws_sns_topic.alerts.arn } }
      },
      {
        Sid       = "RequireTLS"
        Effect    = "Deny"
        Principal = "*"
        Action    = "sqs:*"
        Resource  = aws_sqs_queue.capture[0].arn
        Condition = { Bool = { "aws:SecureTransport" = "false", "aws:PrincipalIsAWSService" = "false" } }
      }
    ]
  })
}

resource "aws_sns_topic_subscription" "capture" {
  count                = var.enable_alert_capture ? 1 : 0
  topic_arn            = aws_sns_topic.alerts.arn
  protocol             = "sqs"
  endpoint             = aws_sqs_queue.capture[0].arn
  raw_message_delivery = true
  depends_on           = [aws_sqs_queue_policy.capture]
}
