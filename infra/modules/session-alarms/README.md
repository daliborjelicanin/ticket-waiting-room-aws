# session-alarms

The session's alarms (D16): the symptoms on resources that exist only while a session runs, so they live in the session stack and cost nothing between sessions. Each one needs a human and links its section of `docs/runbook-alarms.md`. A target answering more than 1% of the ALB's requests with 5xx; unhealthy targets per HTTP service; no running task per service (ECS's free per-service `CPUUtilization`, which every running task reports each minute; Container Insights stays off, D7), which is also the alarm that sees `notification`, the service with no target group, stop. Created with their actions off and armed by `session.sh up` once every one has settled to OK: a new alarm is evaluated over minutes before its metric existed and would email a false ALARM at every session start. `treat_missing_data` is explicit on each: a quiet ALB is healthy, a service that reports nothing is not. Every alarm notifies on ALARM and on OK. The foundation alarms are `modules/observability`, and so is the saga's "needs a human" alert.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | ~> 1.17 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | ~> 6.73 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.74.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [aws_cloudwatch_metric_alarm.no_task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.target_5xx](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.unhealthy_targets](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_alb_arn_suffix"></a> [alb\_arn\_suffix](#input\_alb\_arn\_suffix) | The ALB's ARN suffix, the LoadBalancer dimension of its metrics. | `string` | n/a | yes |
| <a name="input_cluster_name"></a> [cluster\_name](#input\_cluster\_name) | The session's ECS cluster: the ClusterName dimension of ECS's free per-service metrics (Container Insights stays off, D7). | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | twr-<env> (D25): alarm names, and the ECS service names (<prefix>-<service>). | `string` | n/a | yes |
| <a name="input_repository"></a> [repository](#input\_repository) | owner/name of this repository; each alarm description links its docs/runbook-alarms.md section. | `string` | n/a | yes |
| <a name="input_service_names"></a> [service\_names](#input\_service\_names) | Every running service, short names (seat-inventory, notification, ...). | `list(string)` | n/a | yes |
| <a name="input_target_5xx_percent"></a> [target\_5xx\_percent](#input\_target\_5xx\_percent) | Share of ALB requests answered 5xx by a target above which a human looks (D16: 1%). | `number` | `1` | no |
| <a name="input_target_group_arn_suffixes"></a> [target\_group\_arn\_suffixes](#input\_target\_group\_arn\_suffixes) | Per HTTP service, its target group's ARN suffix (the TargetGroup dimension). | `map(string)` | n/a | yes |
| <a name="input_topic_arn"></a> [topic\_arn](#input\_topic\_arn) | The ops-alarms topic (foundation, CMK-encrypted; its key lets CloudWatch publish, D11). | `string` | n/a | yes |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_alarm_names"></a> [alarm\_names](#output\_alarm\_names) | Every alarm this module created: session.sh arms these once the session has settled. |
<!-- END_TF_DOCS -->
