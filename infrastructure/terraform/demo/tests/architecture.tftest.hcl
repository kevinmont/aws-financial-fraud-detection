mock_provider "aws" {}

override_resource {
  target          = aws_sqs_queue.work_dlq
  override_during = plan
  values          = { arn = "arn:aws:sqs:us-east-1:111122223333:fraud-demo-work-dlq" }
}

variables {
  aws_account_id     = "111122223333"
  cursor_signing_key = "offline-synthetic-cursor-key-placeholder-01"
  java_zip           = "main.tf"
  worker_zip         = "main.tf"
}

run "event_pipeline" {
  command = plan

  assert {
    condition     = length(aws_pipes_pipe.transaction) == 2 && length(aws_cloudwatch_metric_alarm.dlq) == 4
    error_message = "The committed work and alert stream paths each need a Pipe and the four failure boundaries need individual DLQ alarms."
  }

  assert {
    condition = (
      aws_sqs_queue.work.visibility_timeout_seconds >= 6 * aws_lambda_function.worker.timeout &&
      jsondecode(aws_sqs_queue.work.redrive_policy).maxReceiveCount == 5 &&
      contains(aws_lambda_event_source_mapping.worker.function_response_types, "ReportBatchItemFailures")
    )
    error_message = "The worker mapping must retain per-record failures and redrive under the configured receive and visibility budget."
  }

  assert {
    condition = alltrue([
      for name, pipe in aws_pipes_pipe.transaction :
      pipe.source_parameters[0].dynamodb_stream_parameters[0].starting_position == "TRIM_HORIZON" &&
      one(jsondecode(pipe.source_parameters[0].filter_criteria[0].filter[0].pattern).eventName) == "INSERT"
    ])
    error_message = "Every Pipe must read retained records and publish only relevant insert events."
  }

  assert {
    condition     = aws_lambda_function.java.runtime == "java25" && aws_lambda_function.worker.runtime == "python3.12"
    error_message = "The managed Lambda runtimes must stay on the two approved versions."
  }

  assert {
    condition = (
      aws_lambda_function.java.reserved_concurrent_executions == -1 &&
      aws_lambda_function.worker.reserved_concurrent_executions == -1 &&
      aws_lambda_event_source_mapping.worker.scaling_config[0].maximum_concurrency == 2
    )
    error_message = "The default demo must use shared concurrency with a two-worker cap."
  }

  assert {
    condition = alltrue([
      for route, settings in aws_apigatewayv2_route.demo :
      settings.authorization_type == (route == "GET /health" ? "NONE" : "JWT")
    ])
    error_message = "Every application operation except liveness requires the Cognito JWT authorizer."
  }
}

run "explicit_reserved_concurrency" {
  command = plan

  variables {
    use_reserved_concurrency = true
  }

  assert {
    condition = (
      aws_lambda_function.java.reserved_concurrent_executions == 10 &&
      aws_lambda_function.worker.reserved_concurrent_executions == 4 &&
      aws_lambda_event_source_mapping.worker.scaling_config[0].maximum_concurrency == 4
    )
    error_message = "Reservation opt-in must preserve the reviewable 10/4 split and worker cap."
  }
}

run "optional_capture" {
  command = plan

  variables {
    enable_alert_capture = false
  }

  assert {
    condition     = length(aws_sqs_queue.capture) == 0 && length(aws_sns_topic_subscription.capture) == 0
    error_message = "Disabling the synthetic smoke subscriber must remove its queue and subscription."
  }
}
