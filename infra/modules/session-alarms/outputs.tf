output "alarm_names" {
  description = "Every alarm this module created: session.sh arms these once the session has settled."
  value = concat(
    [aws_cloudwatch_metric_alarm.target_5xx.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.unhealthy_targets : a.alarm_name],
    [for a in aws_cloudwatch_metric_alarm.no_task : a.alarm_name],
  )
}
