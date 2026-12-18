terraform {
  required_version = "= 1.16.7"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.74.0"
    }
  }
}

variable "aws_account_id" {
  type = string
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

variable "state_prefix" {
  type    = string
  default = "fraud-demo"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,35}$", var.state_prefix))
    error_message = "Choose one short lower-case state prefix."
  }
}

variable "github_repository" {
  description = "Exact GitHub organization/login and repository name."
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "Provide OWNER/REPO."
  }
}

variable "existing_oidc_provider_arn" {
  description = "Reuse the current account's GitHub OIDC provider when available."
  type        = string
  default     = null
  validation {
    condition     = var.existing_oidc_provider_arn == null || var.existing_oidc_provider_arn == "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com"
    error_message = "The supplied ARN must be the target account's GitHub Actions provider."
  }
}

provider "aws" {
  region              = "us-east-1"
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = { Project = var.name_prefix, Component = "terraform-bootstrap" }
  }
}

locals {
  region            = "us-east-1"
  environments      = toset(["aws-plan", "aws-demo", "aws-destroy"])
  privileged        = toset(["aws-demo", "aws-destroy"])
  state_bucket_name = "${var.name_prefix}-${var.aws_account_id}-state"
  assets_arn        = "arn:aws:s3:::${var.name_prefix}-${var.aws_account_id}-frontend"
  state_keys        = ["${var.state_prefix}/demo.tfstate", "${var.state_prefix}/recovery.tfstate"]
  review_plans      = "${var.state_prefix}/plans/"
  regional          = "${local.region}:${var.aws_account_id}"
  role_arn_pattern  = "arn:aws:iam::${var.aws_account_id}:role/${var.name_prefix}-*"
  project_account   = "arn:aws:iam::${var.aws_account_id}:root"
  repository_issuer = "token.actions.githubusercontent.com"
  table_pattern     = "arn:aws:dynamodb:${local.regional}:table/${var.name_prefix}-*"
  transaction_table = "arn:aws:dynamodb:${local.regional}:table/${var.name_prefix}-transactions"
  queue_pattern     = "arn:aws:sqs:${local.regional}:${var.name_prefix}-*"
  function_pattern  = "arn:aws:lambda:${local.regional}:function:${var.name_prefix}-*"
  pipe_pattern      = "arn:aws:pipes:${local.regional}:pipe/${var.name_prefix}-*"
  topic_arn         = "arn:aws:sns:${local.regional}:${var.name_prefix}-alerts"
  cursor_arn        = "arn:aws:ssm:${local.regional}:parameter/${var.name_prefix}/cursor-signing-key"
  log_arns = [
    "arn:aws:logs:${local.regional}:log-group:/aws/lambda/${var.name_prefix}-*",
    "arn:aws:logs:${local.regional}:log-group:/aws/http-api/${var.name_prefix}*"
  ]
}

resource "aws_s3_bucket" "state" {
  bucket = local.state_bucket_name
  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "reviewed_plans" {
  bucket = aws_s3_bucket.state.id
  rule {
    id     = "expire-private-reviewed-plans"
    status = "Enabled"
    filter { prefix = local.review_plans }
    expiration { days = 1 }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }
  rule {
    id     = "remove-expired-plan-markers"
    status = "Enabled"
    filter { prefix = local.review_plans }
    expiration { expired_object_delete_marker = true }
  }
  depends_on = [aws_s3_bucket_versioning.state]
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "RequireTLS"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.state]
}

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.existing_oidc_provider_arn == null ? 1 : 0
  url            = "https://${local.repository_issuer}"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "github" {
  for_each             = local.environments
  name                 = "tf-${var.name_prefix}-${each.key}"
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = var.existing_oidc_provider_arn != null ? var.existing_oidc_provider_arn : aws_iam_openid_connect_provider.github[0].arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.repository_issuer}:aud" = "sts.amazonaws.com"
          "${local.repository_issuer}:sub" = "repo:${var.github_repository}:environment:${each.key}"
        }
      }
    }]
  })
}

output "state_bucket" { value = aws_s3_bucket.state.id }
output "github_role_arns" { value = { for name, role in aws_iam_role.github : name => role.arn } }
output "runtime_permissions_boundary_arn" { value = aws_iam_policy.runtime_boundary.arn }
