terraform {
  required_version = "= 1.16.7"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.74.0"
    }
  }

  backend "s3" {
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

variable "aws_account_id" {
  description = "Explicitly approved AWS account for the demo."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply the 12-digit approved AWS account ID."
  }
}

variable "name_prefix" {
  type    = string
  default = "fraud-demo"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,35}$", var.name_prefix))
    error_message = "Choose a short lower-case name beginning with a letter."
  }
}

variable "cursor_signing_key" {
  description = "Base64url signing key generated from at least 32 random bytes. Supply from protected environment secret."
  type        = string
  ephemeral   = true
  sensitive   = true
  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{43,128}={0,2}$", var.cursor_signing_key))
    error_message = "Supply at least 32 random bytes encoded as base64url."
  }
}

variable "cursor_key_version" {
  description = "Increment when deliberately rotating the SecureString and replacing warm execution environments."
  type        = number
  default     = 1
}

variable "java_zip" {
  description = "Override Java Lambda ZIP path relative to this root, or supply an absolute path."
  type        = string
  default     = "../../../services/transaction-api/target/transaction-api-lambda.zip"
}

variable "worker_zip" {
  description = "Override Python Lambda ZIP path relative to this root, or supply an absolute path."
  type        = string
  default     = "../../../.build/fraud-engine.zip"
}

variable "enable_alert_capture" {
  description = "Provision a private SQS capture subscriber for the approved smoke test."
  type        = bool
  default     = true
}

variable "use_reserved_concurrency" {
  description = "Reserve 14 Lambda slots only for accounts with sufficient regional quota. The default demo works with a shared quota of ten."
  type        = bool
  default     = false
}

provider "aws" {
  region              = "us-east-1"
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = { Project = var.name_prefix }
  }
}

locals {
  region           = "us-east-1"
  java_zip         = abspath(var.java_zip)
  worker_zip       = abspath(var.worker_zip)
  alert_source     = "demo.fraud-detection"
  alert_type       = "FraudAlert.v1"
  scope            = "fraud-api/access"
  frontend_origin  = "https://${aws_cloudfront_distribution.frontend.domain_name}"
  cognito_origin   = "https://${var.name_prefix}-${var.aws_account_id}.auth.${local.region}.amazoncognito.com"
  cognito_issuer   = "https://cognito-idp.${local.region}.amazonaws.com/${aws_cognito_user_pool.demo.id}"
  api_url          = aws_apigatewayv2_api.demo.api_endpoint
  runtime_boundary = "arn:aws:iam::${var.aws_account_id}:policy/${var.name_prefix}-runtime-boundary"
  runtime_functions = {
    java   = "${var.name_prefix}-transaction-api"
    python = "${var.name_prefix}-fraud-engine"
  }
}

module "transactions" {
  source      = "../modules/transaction-table"
  name        = "${var.name_prefix}-transactions"
  enable_pitr = true
}

resource "aws_ssm_parameter" "cursor" {
  name             = "/${var.name_prefix}/cursor-signing-key"
  type             = "SecureString"
  tier             = "Standard"
  value_wo         = var.cursor_signing_key
  value_wo_version = var.cursor_key_version
}

output "frontend_url" { value = local.frontend_origin }
output "cloudfront_distribution_id" { value = aws_cloudfront_distribution.frontend.id }
output "assets_bucket" { value = aws_s3_bucket.frontend.id }
output "api_url" { value = local.api_url }
output "cognito_issuer" { value = local.cognito_issuer }
output "cognito_domain" { value = local.cognito_origin }
output "user_pool_id" { value = aws_cognito_user_pool.demo.id }
output "user_pool_client_id" { value = aws_cognito_user_pool_client.browser.id }
output "table_name" { value = module.transactions.name }
output "stream_arn" { value = module.transactions.stream_arn }
output "worker_function_name" { value = aws_lambda_function.worker.function_name }
output "worker_mapping_uuid" { value = aws_lambda_event_source_mapping.worker.uuid }
output "queue_urls" { value = { for key, queue in local.queues : key => queue.url } }
output "queue_arns" { value = { for key, queue in local.queues : key => queue.arn } }
output "alert_topic_arn" { value = aws_sns_topic.alerts.arn }
