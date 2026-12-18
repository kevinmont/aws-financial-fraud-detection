terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.74.0"
    }
  }
}

variable "name" { type = string }

variable "enable_stream" {
  type    = bool
  default = true
}

variable "enable_pitr" {
  type    = bool
  default = false
}

variable "restore_source_name" {
  type    = string
  default = null
}

variable "restore_date_time" {
  type    = string
  default = null
}

resource "aws_dynamodb_table" "this" {
  name             = var.name
  billing_mode     = "PAY_PER_REQUEST"
  hash_key         = "PK"
  range_key        = "SK"
  stream_enabled   = var.enable_stream
  stream_view_type = var.enable_stream ? "NEW_IMAGE" : null

  restore_source_name    = var.restore_source_name
  restore_date_time      = var.restore_date_time
  restore_to_latest_time = var.restore_source_name != null ? false : null

  dynamic "attribute" {
    for_each = toset(["PK", "SK", "GSI1PK", "GSI1SK", "GSI2PK", "GSI2SK"])
    content {
      name = attribute.value
      type = "S"
    }
  }

  dynamic "global_secondary_index" {
    for_each = toset(["GSI1", "GSI2"])
    content {
      name            = global_secondary_index.value
      projection_type = "KEYS_ONLY"

      key_schema {
        attribute_name = "${global_secondary_index.value}PK"
        key_type       = "HASH"
      }

      key_schema {
        attribute_name = "${global_secondary_index.value}SK"
        key_type       = "RANGE"
      }
    }
  }

  dynamic "point_in_time_recovery" {
    for_each = var.enable_pitr ? [1] : []
    content {
      enabled                 = true
      recovery_period_in_days = point_in_time_recovery.value
    }
  }
}

output "name" { value = aws_dynamodb_table.this.name }
output "arn" { value = aws_dynamodb_table.this.arn }
output "stream_arn" { value = aws_dynamodb_table.this.stream_arn }
