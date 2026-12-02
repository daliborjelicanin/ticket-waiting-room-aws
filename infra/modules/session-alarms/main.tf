# The session's alarms (D16): the symptoms on resources that exist only while a session runs,
# so they live in the session stack, cost nothing between sessions and go when it goes. Each
# needs a human and links its runbook section; the foundation alarms are modules/observability.
#
# Pinned the retro §3 way: treat_missing_data explicit on each (a quiet ALB is healthy; a
# service that reports nothing is not), ok_actions beside alarm_actions so the inbox shows
# recoveries, and every period and evaluation written out.

locals {
  runbook = "https://github.com/${var.repository}/blob/main/docs/runbook-alarms.md"
}

# A service failing: more than target_5xx_percent of the ALB's requests answered 5xx by a target.
resource "aws_cloudwatch_metric_alarm" "target_5xx" {
  alarm_name          = "${var.name_prefix}-alb-target-5xx"
  alarm_description   = "Targets answered more than ${var.target_5xx_percent}% of requests with 5xx. What to do: ${local.runbook}#a-service-answers-5xx"
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.target_5xx_percent
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  treat_missing_data  = "notBreaching" # no requests is not a failure

  metric_query {
    id          = "rate"
    expression  = "IF(requests > 0, 100 * errors / requests, 0)"
    label       = "target 5xx %"
    return_data = true
  }

  metric_query {
    id = "errors"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }

  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }

  alarm_actions = [var.topic_arn]
  ok_actions    = [var.topic_arn]
}

# A crash loop or a target the ALB gave up on, per service.
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  for_each = var.target_group_arn_suffixes

  alarm_name          = "${var.name_prefix}-unhealthy-${each.key}"
  alarm_description   = "${each.key} has unhealthy targets behind the ALB. What to do: ${local.runbook}#a-service-is-unhealthy-or-short-of-tasks"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = var.alb_arn_suffix, TargetGroup = each.value }
  statistic           = "Maximum"
  period              = 60
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  evaluation_periods  = 5
  datapoints_to_alarm = 5
  treat_missing_data  = "breaching" # a target group that reports nothing is not healthy

  alarm_actions = [var.topic_arn]
  ok_actions    = [var.topic_arn]
}

# Fewer tasks than desired for 5 minutes: a crash loop, or a Spot interruption never replaced.
# notification has no target group; this is the alarm that sees it stop.
resource "aws_cloudwatch_metric_alarm" "tasks_short" {
  for_each = toset(var.service_names)

  alarm_name          = "${var.name_prefix}-tasks-short-${each.key}"
  alarm_description   = "${each.key} runs fewer tasks than desired. What to do: ${local.runbook}#a-service-is-unhealthy-or-short-of-tasks"
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  evaluation_periods  = 5
  datapoints_to_alarm = 5
  treat_missing_data  = "breaching" # Container Insights publishes every minute while a service exists

  metric_query {
    id          = "short"
    expression  = "desired - running"
    label       = "tasks short"
    return_data = true
  }

  metric_query {
    id = "desired"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "DesiredTaskCount"
      dimensions  = { ClusterName = var.cluster_name, ServiceName = "${var.name_prefix}-${each.key}" }
      stat        = "Maximum"
      period      = 60
    }
  }

  metric_query {
    id = "running"
    metric {
      namespace   = "ECS/ContainerInsights"
      metric_name = "RunningTaskCount"
      dimensions  = { ClusterName = var.cluster_name, ServiceName = "${var.name_prefix}-${each.key}" }
      stat        = "Minimum"
      period      = 60
    }
  }

  alarm_actions = [var.topic_arn]
  ok_actions    = [var.topic_arn]
}
