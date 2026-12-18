locals {
  runtime_alarms = {
    java_errors     = { function_name = local.runtime_functions.java, metric = "Errors" }
    java_throttle   = { function_name = local.runtime_functions.java, metric = "Throttles" }
    worker_errors   = { function_name = local.runtime_functions.python, metric = "Errors" }
    worker_throttle = { function_name = local.runtime_functions.python, metric = "Throttles" }
  }
}

resource "aws_cloudwatch_metric_alarm" "lambda" {
  for_each            = local.runtime_alarms
  alarm_name          = "${var.name_prefix}-${replace(each.key, "_", "-")}"
  namespace           = "AWS/Lambda"
  metric_name         = each.value.metric
  dimensions          = { FunctionName = each.value.function_name }
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  period              = 60
  statistic           = "Sum"
  threshold           = 1
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "queue_age" {
  alarm_name          = "${var.name_prefix}-work-age"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateAgeOfOldestMessage"
  dimensions          = { QueueName = aws_sqs_queue.work.name }
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  period              = 60
  statistic           = "Maximum"
  threshold           = 60
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "dlq" {
  for_each            = toset(["work_dlq", "ingest_pipe_dlq", "alert_pipe_dlq", "alert_rule_dlq"])
  alarm_name          = "${var.name_prefix}-${replace(each.key, "_", "-")}-depth"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = local.queues[each.key].name }
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  period              = 60
  statistic           = "Maximum"
  threshold           = 1
  treat_missing_data  = "notBreaching"
}
