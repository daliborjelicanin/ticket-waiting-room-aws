output "alarm_names" {
  description = "Every alarm this module created, for the drill and the runbook."
  value = concat(
    [aws_cloudwatch_metric_alarm.target_5xx.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.unhealthy_targets : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.tasks_short : a.alarm_name],
  )
}
