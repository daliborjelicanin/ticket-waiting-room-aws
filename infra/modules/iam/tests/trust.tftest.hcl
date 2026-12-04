# The D21 seam: the task roles' trust is an input. ECS now; EKS Pod Identity in Phase 3, scoped
# to the service's own service account. Everything else keeps the trust it has.
mock_provider "aws" {
  override_during = plan

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-central-1"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }
}

variables {
  name_prefix              = "twr-test"
  permissions_boundary_arn = "arn:aws:iam::aws:policy/twr-test-boundary"
  kms_key_arn              = "arn:aws:kms:eu-central-1:aws:key/test"
  seat_table_arn           = "arn:aws:dynamodb:eu-central-1:aws:table/twr-test-seat-inventory"
  connections_table_arn    = "arn:aws:dynamodb:eu-central-1:aws:table/twr-test-connections"
  queue_arns = {
    ticket-issuance                  = "arn:aws:sqs:eu-central-1:aws:twr-test-ticket-issuance"
    qr-generation                    = "arn:aws:sqs:eu-central-1:aws:twr-test-qr-generation"
    purchase-confirmed-notifications = "arn:aws:sqs:eu-central-1:aws:twr-test-purchase-confirmed-notifications"
    queue-admissions                 = "arn:aws:sqs:eu-central-1:aws:twr-test-queue-admissions"
  }
  topic_arns = {
    purchase-confirmed = "arn:aws:sns:eu-central-1:aws:twr-test-purchase-confirmed"
  }
  qr_bucket_arn = "arn:aws:s3:::twr-test-qr"
  repository_arns = {
    waiting-room-service     = "arn:aws:ecr:eu-central-1:aws:repository/twr-test-waiting-room-service"
    seat-inventory-service   = "arn:aws:ecr:eu-central-1:aws:repository/twr-test-seat-inventory-service"
    checkout-payment-service = "arn:aws:ecr:eu-central-1:aws:repository/twr-test-checkout-payment-service"
    ticket-issuance-service  = "arn:aws:ecr:eu-central-1:aws:repository/twr-test-ticket-issuance-service"
    notification-service     = "arn:aws:ecr:eu-central-1:aws:repository/twr-test-notification-service"
    reconciliation-task      = "arn:aws:ecr:eu-central-1:aws:repository/twr-test-reconciliation-task"
  }
  collector_repository_arn = "arn:aws:ecr:eu-central-1:aws:repository/twr-test-mirror/collector"
  log_groups = {
    ecs      = { waiting-room = "/twr/test/ecs/waiting-room", seat-inventory = "/twr/test/ecs/seat-inventory", checkout = "/twr/test/ecs/checkout", issuance = "/twr/test/ecs/issuance", notification = "/twr/test/ecs/notification", migrate = "/twr/test/ecs/migrate", reconcile = "/twr/test/ecs/reconcile" }
    lambda   = { hold-cleanup = "/aws/lambda/twr-test-hold-cleanup", qr-generation = "/aws/lambda/twr-test-qr-generation", queue-notifier = "/aws/lambda/twr-test-queue-notifier" }
    apigw    = { rest = "/twr/test/apigw/rest", websocket = "/twr/test/apigw/websocket" }
    metrics  = "/twr/test/metrics"
    ecs_exec = "/twr/test/ecs-exec"
    saga     = "/twr/test/saga"
  }
  lambda_function_names      = { hold-cleanup = "twr-test-hold-cleanup", qr-generation = "twr-test-qr-generation", queue-notifier = "twr-test-queue-notifier" }
  collector_config_parameter = "/twr/test/collector-config"
  db = {
    instance_identifier  = "twr-test"
    service_secret_names = { checkout = "twr-test/db/checkout_app", ticketing = "twr-test/db/ticketing_app", reconcile = "twr-test/db/reconcile_app" }
  }
  saga_state_machine_name = "twr-test-checkout-saga"
  ses_from_address        = "owner@example.com"
}

run "ecs_trust_by_default" {
  command = plan

  assert {
    condition     = one(one(data.aws_iam_policy_document.trust["seat-inventory-task"].statement).principals).identifiers == toset(["ecs-tasks.amazonaws.com"])
    error_message = "A task role is assumed by ECS tasks by default."
  }

  assert {
    condition     = jsonencode(one(data.aws_iam_policy_document.trust["seat-inventory-task"].statement).actions) == jsonencode(["sts:AssumeRole"])
    error_message = "ECS needs sts:AssumeRole only."
  }

  assert {
    condition     = contains([for c in one(data.aws_iam_policy_document.trust["seat-inventory-task"].statement).condition : c.variable], "aws:SourceArn")
    error_message = "An ECS task role keeps its aws:SourceArn condition."
  }
}

run "eks_pod_identity_for_task_roles_only" {
  command = plan

  variables {
    workload_platform = "eks"
  }

  assert {
    condition     = one(one(data.aws_iam_policy_document.trust["checkout-task"].statement).principals).identifiers == toset(["pods.eks.amazonaws.com"])
    error_message = "On EKS a task role is assumed through Pod Identity."
  }

  assert {
    condition     = jsonencode(sort(one(data.aws_iam_policy_document.trust["checkout-task"].statement).actions)) == jsonencode(["sts:AssumeRole", "sts:TagSession"])
    error_message = "Pod Identity needs sts:TagSession beside sts:AssumeRole."
  }

  assert {
    condition = anytrue([for c in one(data.aws_iam_policy_document.trust["checkout-task"].statement).condition :
    (c.variable == "aws:RequestTag/kubernetes-service-account" && contains(c.values, "checkout"))])
    error_message = "Only the service's own service account may assume its role."
  }

  assert {
    condition     = one(one(data.aws_iam_policy_document.trust["checkout-execution"].statement).principals).identifiers == toset(["ecs-tasks.amazonaws.com"])
    error_message = "The execution roles stay ECS's."
  }

  assert {
    condition     = one(one(data.aws_iam_policy_document.trust["hold-cleanup-lambda"].statement).principals).identifiers == toset(["lambda.amazonaws.com"])
    error_message = "Roles that are not task roles keep their trust."
  }
}

run "an_unknown_platform_is_refused" {
  command = plan

  variables {
    workload_platform = "lambda"
  }

  expect_failures = [var.workload_platform]
}
