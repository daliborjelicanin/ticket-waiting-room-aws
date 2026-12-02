variable "name_prefix" {
  description = "twr-<env> (D25): alarm names, and the ECS service names (<prefix>-<service>)."
  type        = string
}

variable "topic_arn" {
  description = "The ops-alarms topic (foundation, CMK-encrypted; its key lets CloudWatch publish, D11)."
  type        = string
}

variable "repository" {
  description = "owner/name of this repository; each alarm description links its docs/runbook-alarms.md section."
  type        = string
}

variable "alb_arn_suffix" {
  description = "The ALB's ARN suffix, the LoadBalancer dimension of its metrics."
  type        = string
}

variable "target_group_arn_suffixes" {
  description = "Per HTTP service, its target group's ARN suffix (the TargetGroup dimension)."
  type        = map(string)
}

variable "cluster_name" {
  description = "The session's ECS cluster: the ClusterName dimension of ECS's free per-service metrics (Container Insights stays off, D7)."
  type        = string
}

variable "service_names" {
  description = "Every running service, short names (seat-inventory, notification, ...)."
  type        = list(string)
}

variable "target_5xx_percent" {
  description = "Share of ALB requests answered 5xx by a target above which a human looks (D16: 1%)."
  type        = number
  default     = 1
}
