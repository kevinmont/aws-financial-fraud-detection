resource "aws_iam_role_policy" "state_access" {
  for_each = local.environments
  role     = aws_iam_role.github[each.key].name
  name     = "versioned-state-and-locks"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = aws_s3_bucket.state.arn
        Condition = { StringLike = { "s3:prefix" = [var.state_prefix, "${var.state_prefix}/*"] } }
      },
      {
        Effect   = "Allow"
        Action   = each.key == "aws-plan" ? ["s3:GetObject"] : ["s3:GetObject", "s3:PutObject"]
        Resource = [for key in local.state_keys : "${aws_s3_bucket.state.arn}/${key}"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = [for key in local.state_keys : "${aws_s3_bucket.state.arn}/${key}.tflock"]
      },
      {
        Effect   = "Allow"
        Action   = each.key == "aws-plan" ? "s3:PutObject" : "s3:GetObject"
        Resource = "${aws_s3_bucket.state.arn}/${local.review_plans}*"
      }
    ]
  })
}

resource "aws_iam_policy" "runtime_boundary" {
  name = "${var.name_prefix}-runtime-boundary"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query", "dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator", "dynamodb:ListStreams"]
        Resource = [local.transaction_table, "${local.transaction_table}/index/*", "${local.transaction_table}/stream/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:SendMessage"]
        Resource = local.queue_pattern
      },
      {
        Effect    = "Allow"
        Action    = "events:PutEvents"
        Resource  = "arn:aws:events:${local.regional}:event-bus/default"
        Condition = { StringEquals = { "events:source" = "demo.fraud-detection" } }
      },
      {
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = local.cursor_arn
      },
      {
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = "arn:aws:kms:${local.regional}:key/*"
        Condition = {
          StringEquals = { "kms:ViaService" = "ssm.${local.region}.amazonaws.com", "kms:EncryptionContext:PARAMETER_ARN" = local.cursor_arn }
        }
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = local.topic_arn
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = "arn:aws:kms:${local.regional}:key/*"
        Condition = {
          StringEquals = { "kms:EncryptionContext:aws:sns:topicArn" = local.topic_arn }
        }
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = local.log_arns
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

resource "aws_iam_role_policy" "inspection" {
  for_each = local.environments
  role     = aws_iam_role.github[each.key].name
  name     = "inspect-fraud-project"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:ListRoleTags"]
        Resource = local.role_arn_pattern
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetBucket*", "s3:GetEncryptionConfiguration", "s3:ListBucket", "s3:ListBucketVersions"]
        Resource = local.assets_arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${local.assets_arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = "apigateway:GET"
        Resource = ["arn:aws:apigateway:${local.region}::/apis", "arn:aws:apigateway:${local.region}::/apis/*", "arn:aws:apigateway:${local.region}::/tags/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeTable", "dynamodb:DescribeContinuousBackups", "dynamodb:DescribeTimeToLive", "dynamodb:ListTagsOfResource"]
        Resource = local.table_pattern
      },
      {
        Effect   = "Allow"
        Action   = ["lambda:GetFunction", "lambda:GetFunctionConfiguration", "lambda:GetPolicy", "lambda:GetFunctionConcurrency", "lambda:ListTags"]
        Resource = local.function_pattern
      },
      {
        Effect   = "Allow"
        Action   = ["pipes:DescribePipe", "pipes:ListTagsForResource"]
        Resource = local.pipe_pattern
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:GetQueueUrl", "sqs:GetQueueAttributes", "sqs:ListQueueTags"]
        Resource = local.queue_pattern
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:ListTagsForResource"]
        Resource = local.cursor_arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:ListTagsForResource", "logs:FilterLogEvents"]
        Resource = local.log_arns
      },
      {
        Effect   = "Allow"
        Action   = ["sns:GetTopicAttributes", "sns:GetSubscriptionAttributes", "sns:ListTagsForResource"]
        Resource = [local.topic_arn, "${local.topic_arn}:*"]
      },
      {
        Effect   = "Allow"
        Action   = ["events:DescribeRule", "events:ListTargetsByRule", "events:ListTagsForResource"]
        Resource = "arn:aws:events:${local.regional}:rule/${var.name_prefix}-*"
      },
      {
        Effect = "Allow"
        Action = [
          "cloudfront:GetDistribution", "cloudfront:GetDistributionConfig", "cloudfront:GetFunction", "cloudfront:DescribeFunction",
          "cloudfront:GetOriginAccessControl", "cloudfront:GetCachePolicy", "cloudfront:GetResponseHeadersPolicy", "cloudfront:ListTagsForResource",
          "cloudwatch:DescribeAlarms", "cloudwatch:ListTagsForResource", "logs:DescribeLogGroups", "ssm:DescribeParameters",
          "lambda:GetEventSourceMapping", "lambda:ListVersionsByFunction", "kms:DescribeKey", "kms:GetKeyPolicy", "kms:GetKeyRotationStatus",
          "kms:ListAliases", "kms:ListResourceTags", "cognito-idp:DescribeUserPool", "cognito-idp:DescribeUserPoolClient", "cognito-idp:DescribeUserPoolDomain",
          "cognito-idp:GetGroup", "cognito-idp:DescribeResourceServer", "cognito-idp:ListTagsForResource"
        ]
        Resource = "*"
      }
    ]
  })
}

locals {
  service_write_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["apigateway:POST", "apigateway:PUT", "apigateway:PATCH"]
        Resource = ["arn:aws:apigateway:${local.region}::/apis", "arn:aws:apigateway:${local.region}::/apis/*", "arn:aws:apigateway:${local.region}::/tags/*"]
      },
      {
        Effect    = "Allow"
        Action    = "iam:CreateServiceLinkedRole"
        Resource  = "arn:aws:iam::${var.aws_account_id}:role/aws-service-role/ops.apigateway.amazonaws.com/AWSServiceRoleForAPIGateway"
        Condition = { StringEquals = { "iam:AWSServiceName" = "ops.apigateway.amazonaws.com" } }
      },
      {
        Effect    = "Allow"
        Action    = ["lambda:CreateEventSourceMapping", "lambda:UpdateEventSourceMapping"]
        Resource  = "*"
        Condition = { ArnLike = { "lambda:FunctionArn" = local.function_pattern } }
      },
      {
        Effect = "Allow"
        Action = [
          "cloudfront:CreateDistribution", "cloudfront:UpdateDistribution", "cloudfront:CreateDistributionWithTags", "cloudfront:CreateInvalidation",
          "cloudfront:CreateFunction", "cloudfront:UpdateFunction", "cloudfront:PublishFunction", "cloudfront:CreateOriginAccessControl",
          "cloudfront:UpdateOriginAccessControl", "cloudfront:CreateCachePolicy", "cloudfront:UpdateCachePolicy", "cloudfront:CreateResponseHeadersPolicy",
          "cloudfront:UpdateResponseHeadersPolicy", "cloudfront:TagResource", "cloudfront:UntagResource",
          "cloudwatch:PutMetricAlarm", "cloudwatch:TagResource", "cloudwatch:UntagResource", "logs:CreateLogDelivery", "logs:UpdateLogDelivery", "logs:GetLogDelivery",
          "logs:ListLogDeliveries", "logs:DescribeResourcePolicies", "logs:PutResourcePolicy", "logs:ListTagsLogGroup",
          "cognito-idp:CreateUserPool", "cognito-idp:UpdateUserPool", "cognito-idp:CreateUserPoolClient", "cognito-idp:UpdateUserPoolClient",
          "cognito-idp:CreateResourceServer", "cognito-idp:UpdateResourceServer", "cognito-idp:CreateUserPoolDomain", "cognito-idp:UpdateUserPoolDomain",
          "cognito-idp:CreateGroup", "cognito-idp:UpdateGroup", "cognito-idp:TagResource", "cognito-idp:UntagResource"
        ]
        Resource = "*"
      },
      {
        Effect    = "Allow"
        Action    = "kms:CreateKey"
        Resource  = "*"
        Condition = { StringEquals = { "aws:RequestTag/Project" = var.name_prefix } }
      },
      {
        Effect    = "Allow"
        Action    = ["kms:PutKeyPolicy", "kms:UpdateKeyDescription", "kms:TagResource", "kms:UntagResource", "kms:CreateAlias", "kms:UpdateAlias"]
        Resource  = ["arn:aws:kms:${local.regional}:key/*", "arn:aws:kms:${local.regional}:alias/${var.name_prefix}-alerts"]
        Condition = { StringEqualsIfExists = { "aws:ResourceTag/Project" = var.name_prefix } }
      }
    ]
  })
}

resource "aws_iam_role_policy" "service_writes" {
  for_each = toset(["aws-demo"])
  role     = aws_iam_role.github[each.key].name
  name     = "manage-fraud-service-configuration"
  policy   = local.service_write_policy
}

resource "aws_iam_policy" "destroy_service_writes" {
  name   = "${var.name_prefix}-destroy-service-configuration"
  policy = local.service_write_policy
}

resource "aws_iam_role_policy_attachment" "destroy_service_writes" {
  role       = aws_iam_role.github["aws-destroy"].name
  policy_arn = aws_iam_policy.destroy_service_writes.arn
}

resource "aws_iam_role_policy" "cleanup" {
  role = aws_iam_role.github["aws-destroy"].name
  name = "approved-destroy-and-restore"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:DeleteBucket", "s3:DeleteBucketPolicy"], Resource = local.assets_arn },
      { Effect = "Allow", Action = ["s3:DeleteObject", "s3:DeleteObjectVersion"], Resource = "${local.assets_arn}/*" },
      { Effect = "Allow", Action = ["iam:DeleteRolePolicy", "iam:DeleteRole"], Resource = local.role_arn_pattern },
      { Effect = "Allow", Action = ["dynamodb:RestoreTableToPointInTime", "dynamodb:DeleteTable"], Resource = local.table_pattern },
      { Effect = "Allow", Action = ["lambda:DeleteFunction", "lambda:DeleteFunctionConcurrency", "lambda:RemovePermission"], Resource = local.function_pattern },
      { Effect = "Allow", Action = "sqs:DeleteQueue", Resource = local.queue_pattern },
      { Effect = "Allow", Action = "pipes:DeletePipe", Resource = local.pipe_pattern },
      { Effect = "Allow", Action = ["events:RemoveTargets", "events:DeleteRule"], Resource = "arn:aws:events:${local.regional}:rule/${var.name_prefix}-*" },
      { Effect = "Allow", Action = ["sns:Unsubscribe", "sns:DeleteTopic"], Resource = [local.topic_arn, "${local.topic_arn}:*"] },
      { Effect = "Allow", Action = "ssm:DeleteParameter", Resource = local.cursor_arn },
      { Effect = "Allow", Action = "logs:DeleteLogGroup", Resource = local.log_arns },
      {
        Effect   = "Allow"
        Action   = "apigateway:DELETE"
        Resource = ["arn:aws:apigateway:${local.region}::/apis/*", "arn:aws:apigateway:${local.region}::/tags/*"]
      },
      {
        Effect = "Allow"
        Action = [
          "cloudfront:DeleteDistribution", "cloudfront:DeleteFunction", "cloudfront:DeleteOriginAccessControl", "cloudfront:DeleteCachePolicy",
          "cloudfront:DeleteResponseHeadersPolicy", "cloudwatch:DeleteAlarms", "logs:DeleteLogDelivery", "lambda:DeleteEventSourceMapping",
          "cognito-idp:DeleteGroup", "cognito-idp:DeleteResourceServer", "cognito-idp:DeleteUserPoolDomain", "cognito-idp:DeleteUserPoolClient", "cognito-idp:DeleteUserPool"
        ]
        Resource = "*"
      },
      {
        Effect    = "Allow"
        Action    = "kms:ScheduleKeyDeletion"
        Resource  = "arn:aws:kms:${local.regional}:key/*"
        Condition = { StringEquals = { "aws:ResourceTag/Project" = var.name_prefix } }
      },
      { Effect = "Allow", Action = "kms:DeleteAlias", Resource = "arn:aws:kms:${local.regional}:alias/${var.name_prefix}-alerts" }
    ]
  })
}

resource "aws_iam_role_policy" "project_writes" {
  for_each = local.privileged
  role     = aws_iam_role.github[each.key].name
  name     = "manage-fraud-project"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "iam:CreateRole"
        Resource  = local.role_arn_pattern
        Condition = { StringEquals = { "iam:PermissionsBoundary" = aws_iam_policy.runtime_boundary.arn } }
      },
      {
        Effect   = "Allow"
        Action   = ["iam:PutRolePolicy", "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole"]
        Resource = local.role_arn_pattern
      },
      {
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = local.role_arn_pattern
        Condition = {
          StringEquals = { "iam:PassedToService" = ["lambda.amazonaws.com", "pipes.amazonaws.com", "events.amazonaws.com"] }
        }
      },
      {
        Effect   = "Allow"
        Action   = ["s3:CreateBucket", "s3:PutBucketPublicAccessBlock", "s3:PutBucketPolicy", "s3:PutBucketTagging", "s3:PutEncryptionConfiguration", "s3:PutBucketOwnershipControls"]
        Resource = local.assets_arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = "${local.assets_arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:CreateTable", "dynamodb:UpdateTable", "dynamodb:UpdateContinuousBackups", "dynamodb:TagResource", "dynamodb:UntagResource", "dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:PutItem", "dynamodb:DescribeStream", "dynamodb:ListStreams"]
        Resource = [local.table_pattern, "${local.table_pattern}/index/*", "${local.table_pattern}/stream/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["lambda:CreateFunction", "lambda:UpdateFunctionCode", "lambda:UpdateFunctionConfiguration", "lambda:PutFunctionConcurrency", "lambda:AddPermission", "lambda:TagResource", "lambda:UntagResource"]
        Resource = local.function_pattern
      },
      {
        Effect   = "Allow"
        Action   = "lambda:GetLayerVersion"
        Resource = ["arn:aws:lambda:${local.region}:615299751070:layer:AWSOpenTelemetryDistroJava:20", "arn:aws:lambda:${local.region}:615299751070:layer:AWSOpenTelemetryDistroPython:35"]
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:CreateQueue", "sqs:SetQueueAttributes", "sqs:TagQueue", "sqs:UntagQueue", "sqs:ReceiveMessage", "sqs:DeleteMessage"]
        Resource = local.queue_pattern
      },
      {
        Effect   = "Allow"
        Action   = ["pipes:CreatePipe", "pipes:UpdatePipe", "pipes:StartPipe", "pipes:StopPipe", "pipes:TagResource", "pipes:UntagResource"]
        Resource = local.pipe_pattern
      },
      {
        Effect   = "Allow"
        Action   = ["events:PutRule", "events:PutTargets", "events:TagResource", "events:UntagResource"]
        Resource = "arn:aws:events:${local.regional}:rule/${var.name_prefix}-*"
      },
      {
        Effect   = "Allow"
        Action   = ["sns:CreateTopic", "sns:SetTopicAttributes", "sns:Subscribe", "sns:SetSubscriptionAttributes", "sns:TagResource", "sns:UntagResource"]
        Resource = [local.topic_arn, "${local.topic_arn}:*"]
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:PutParameter", "ssm:AddTagsToResource", "ssm:RemoveTagsFromResource"]
        Resource = local.cursor_arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:PutRetentionPolicy", "logs:TagResource", "logs:UntagResource"]
        Resource = local.log_arns
      }
    ]
  })
}
