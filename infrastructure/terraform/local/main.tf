terraform {
  required_version = "= 1.16.7"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.74.0"
    }
  }
}

variable "endpoint_url" {
  description = "LocalStack gateway as seen from Terraform."
  type        = string
  default     = "http://127.0.0.1:4566"
  validation {
    condition     = can(regex("^http://(localhost|127\\.0\\.0\\.1|localstack)(:[0-9]+)?$", var.endpoint_url))
    error_message = "Use an explicit HTTP endpoint on localhost, loopback, or the localstack Compose service."
  }
}

variable "name_prefix" {
  type    = string
  default = "fraud-demo-local"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,35}$", var.name_prefix))
    error_message = "Choose a short lower-case name beginning with a letter."
  }
}

variable "enable_eventbridge_target" {
  description = "Disable only when the LocalStack probe establishes that the EventBridge SNS target is unsupported."
  type        = bool
  default     = true
}

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
  skip_requesting_account_id  = true

  endpoints {
    dynamodb    = var.endpoint_url
    eventbridge = var.endpoint_url
    sns         = var.endpoint_url
    sqs         = var.endpoint_url
    sts         = var.endpoint_url
  }
}

locals {
  queue_suffixes = {
    work            = "work"
    work_dlq        = "work-dlq"
    ingest_pipe_dlq = "ingest-pipe-dlq"
    alert_pipe_dlq  = "alert-pipe-dlq"
    alert_rule_dlq  = "alert-rule-dlq"
    alert_capture   = "alert-capture"
  }
  dead_letter_queues = {
    for key, suffix in local.queue_suffixes : key => suffix if key != "work" && key != "alert_capture"
  }
  queues = merge(aws_sqs_queue.dead_letter, {
    work          = aws_sqs_queue.work
    alert_capture = aws_sqs_queue.alert_capture
  })
}

module "transactions" {
  source = "../modules/transaction-table"
  name   = "${var.name_prefix}-transactions"
}

resource "aws_sqs_queue" "dead_letter" {
  for_each                  = local.dead_letter_queues
  name                      = "${var.name_prefix}-${each.value}"
  message_retention_seconds = 1209600
}

resource "aws_sqs_queue" "work" {
  name                       = "${var.name_prefix}-${local.queue_suffixes.work}"
  visibility_timeout_seconds = 5
  receive_wait_time_seconds  = 2
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dead_letter["work_dlq"].arn
    maxReceiveCount     = 5
  })
}

resource "aws_sqs_queue" "alert_capture" {
  name                      = "${var.name_prefix}-${local.queue_suffixes.alert_capture}"
  receive_wait_time_seconds = 2
}

resource "aws_sns_topic" "alerts" {
  name = "${var.name_prefix}-alerts"
}

resource "aws_sqs_queue_policy" "alert_capture" {
  queue_url = aws_sqs_queue.alert_capture.url
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "sns.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.alert_capture.arn
      Condition = { ArnEquals = { "aws:SourceArn" = aws_sns_topic.alerts.arn } }
    }]
  })
}

resource "aws_sns_topic_subscription" "alert_capture" {
  topic_arn            = aws_sns_topic.alerts.arn
  protocol             = "sqs"
  endpoint             = aws_sqs_queue.alert_capture.arn
  raw_message_delivery = true
  depends_on           = [aws_sqs_queue_policy.alert_capture]
}

resource "aws_cloudwatch_event_rule" "alerts" {
  count = var.enable_eventbridge_target ? 1 : 0
  name  = "${var.name_prefix}-alerts"
  event_pattern = jsonencode({
    source        = ["demo.fraud-detection"]
    "detail-type" = ["FraudAlert.v1"]
    detail        = { schemaVersion = [1] }
  })
}

resource "aws_sns_topic_policy" "alerts" {
  count = var.enable_eventbridge_target ? 1 : 0
  arn   = aws_sns_topic.alerts.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = aws_sns_topic.alerts.arn
    }]
  })
}

resource "aws_cloudwatch_event_target" "alerts" {
  count      = var.enable_eventbridge_target ? 1 : 0
  rule       = aws_cloudwatch_event_rule.alerts[0].name
  target_id  = "fraud-alerts"
  arn        = aws_sns_topic.alerts.arn
  depends_on = [aws_sns_topic_policy.alerts]
}

output "table_name" { value = module.transactions.name }
output "stream_arn" { value = module.transactions.stream_arn }
output "queue_names" { value = { for key, queue in local.queues : key => queue.name } }
output "queue_urls" { value = { for key, queue in local.queues : key => queue.url } }
output "queue_arns" { value = { for key, queue in local.queues : key => queue.arn } }
output "alert_topic_arn" { value = aws_sns_topic.alerts.arn }
