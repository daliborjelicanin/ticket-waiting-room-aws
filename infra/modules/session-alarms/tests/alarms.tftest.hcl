# Session alarms (D16): each reaches the topic both ways, and the missing-data treatment is the
# one that keeps it honest: a quiet ALB is healthy, a service reporting nothing is not.
mock_provider "aws" {
  override_during = plan
}

variables {
  name_prefix               = "twr-test"
  topic_arn                 = "arn:aws:sns:eu-central-1:aws:twr-test-ops-alarms"
  repository                = "owner/repo"
  alb_arn_suffix            = "app/twr-test/abc"
  target_group_arn_suffixes = { seat-inventory = "targetgroup/twr-test-seat/abc", checkout = "targetgroup/twr-test-checkout/def" }
  cluster_name              = "twr-test"
  service_names             = ["seat-inventory", "checkout", "notification"]
}

run "every_alarm_reaches_the_topic_both_ways" {
  command = plan

  assert {
    condition = alltrue(concat(
      [contains(aws_cloudwatch_metric_alarm.target_5xx.alarm_actions, var.topic_arn), contains(aws_cloudwatch_metric_alarm.target_5xx.ok_actions, var.topic_arn)],
      [for a in aws_cloudwatch_metric_alarm.unhealthy_targets : (contains(a.alarm_actions, var.topic_arn) && contains(a.ok_actions, var.topic_arn))],
      [for a in aws_cloudwatch_metric_alarm.tasks_short : (contains(a.alarm_actions, var.topic_arn) && contains(a.ok_actions, var.topic_arn))],
    ))
    error_message = "Every alarm notifies on ALARM and on OK."
  }
}

run "missing_data_is_treated_deliberately" {
  command = plan

  assert {
    condition     = aws_cloudwatch_metric_alarm.target_5xx.treat_missing_data == "notBreaching"
    error_message = "No requests is not a failure."
  }

  assert {
    condition = alltrue(concat(
      [for a in aws_cloudwatch_metric_alarm.unhealthy_targets : (a.treat_missing_data == "breaching")],
      [for a in aws_cloudwatch_metric_alarm.tasks_short : (a.treat_missing_data == "breaching")],
    ))
    error_message = "A service that reports nothing is not healthy."
  }
}

run "every_service_is_watched" {
  command = plan

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.tasks_short) == 3 && contains(keys(aws_cloudwatch_metric_alarm.tasks_short), "notification")
    error_message = "Every service, notification (no target group) included, has a task-count alarm."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.unhealthy_targets) == 2
    error_message = "Every target group has an unhealthy-target alarm."
  }
}
