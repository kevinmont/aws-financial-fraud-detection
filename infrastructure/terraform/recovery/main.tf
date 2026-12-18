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
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply the 12-digit approved AWS account ID."
  }
}

variable "name_prefix" {
  type    = string
  default = "fraud-demo"
}

variable "source_table_name" {
  type = string
  validation {
    condition     = var.source_table_name == "${var.name_prefix}-transactions"
    error_message = "Use the live transaction table in this project's approved stack."
  }
}

variable "restore_table_name" {
  type = string
  validation {
    condition     = startswith(var.restore_table_name, "${var.name_prefix}-restore-") && length(var.restore_table_name) > length("${var.name_prefix}-restore-") && can(regex("^[A-Za-z0-9_-]{3,255}$", var.restore_table_name))
    error_message = "Choose a unique temporary table name beginning with the project prefix followed by -restore-."
  }
}

variable "restore_date_time" {
  type = string
  validation {
    condition     = can(formatdate("YYYY-MM-DD", var.restore_date_time)) && endswith(var.restore_date_time, "Z")
    error_message = "Supply an explicit UTC recovery timestamp in RFC 3339 format."
  }
}

provider "aws" {
  region              = "us-east-1"
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = { Project = var.name_prefix, Component = "temporary-restore" }
  }
}

module "restored_transactions" {
  source              = "../modules/transaction-table"
  name                = var.restore_table_name
  enable_stream       = false
  restore_source_name = var.source_table_name
  restore_date_time   = var.restore_date_time
}

output "table_name" { value = module.restored_transactions.name }
output "restore_date_time" { value = var.restore_date_time }
