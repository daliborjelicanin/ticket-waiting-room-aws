variable "account_id" {
  description = "The only account this root may touch (provider allowed_account_ids). Supplied at run time by infra/scripts/tf-env.sh or a masked CI variable, never committed (CLAUDE.md, Secrets and Identifiers)."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be a 12-digit AWS account id."
  }
}

variable "region" {
  description = "Home region."
  type        = string
  default     = "eu-central-1"
}

variable "env" {
  description = "Environment name, the middle part of every resource name (twr-<env>-..., D25)."
  type        = string
  default     = "dev"
}

variable "enable_alb" {
  description = "Internal ALB, VPC Link v2, the /{proxy+} private integration, deployment and stage (D5). Off = the REST API has no stage."
  type        = bool
  default     = false
}

variable "enable_waf" {
  description = "Web ACL on the REST stage, with logging (D6). Needs enable_alb: the ACL attaches to the stage."
  type        = bool
  default     = false

  validation {
    condition     = !var.enable_waf || var.enable_alb
    error_message = "enable_waf needs enable_alb: without the ALB there is no stage to attach the ACL to."
  }
}

variable "enable_nat" {
  description = "NAT gateway and the app tier's default routes (D4). Needed by anything that starts an ECS task; not by the edge alone."
  type        = bool
  default     = false
}

variable "nat_mode" {
  description = "zonal (sessions: one gateway in AZ a) or regional (the production shape, D4)."
  type        = string
  default     = "zonal"

  validation {
    condition     = contains(["zonal", "regional"], var.nat_mode)
    error_message = "nat_mode is zonal or regional."
  }
}

variable "waf_baseline_mode" {
  description = "AWS managed baseline on the whole stage (D5, D6): block. Reviewed 2026-11-20 against a full session's traffic in count mode, the saga's own calls back through the stage and the refund path included: no baseline rule matched. count stays for reviewing a new kind of traffic before it meets the block."
  type        = string
  default     = "block"

  validation {
    condition     = contains(["count", "block"], var.waf_baseline_mode)
    error_message = "waf_baseline_mode is count or block."
  }
}

variable "loadtest_allow_cidr" {
  description = "The load test runner's address (a.b.c.d/32), allowed ahead of the buyer rules for the concurrency proof only. Pass with -var at apply time; never committed, never in a tfvars file (D6, CLAUDE.md Secrets)."
  type        = string
  default     = null
  sensitive   = true
}

variable "services" {
  description = "ECS services to run (D7, D23), brought up in order by infra/scripts/session.sh. Needs enable_nat (ECR, logs, Cognito's JWKS) and, for an HTTP service, enable_alb."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.services : contains(["seat-inventory", "waiting-room", "checkout", "issuance", "notification"], s)])
    error_message = "One of seat-inventory, waiting-room, checkout, issuance, notification."
  }

  validation {
    condition     = !(contains(var.services, "checkout") || contains(var.services, "issuance")) || var.enable_db
    error_message = "checkout and issuance need enable_db, and their databases migrated first: bring them up with infra/scripts/session.sh up (D23)."
  }

  validation {
    condition     = !contains(var.services, "waiting-room") || var.enable_cache
    error_message = "waiting-room needs enable_cache: its queue is Valkey (D8)."
  }

  validation {
    condition     = length(var.services) == 0 || (var.enable_nat && var.enable_alb)
    error_message = "Services need enable_nat (nothing in a task starts without egress, D4) and enable_alb (their routes)."
  }
}

variable "image_digests" {
  description = "Deployed image digest per Gradle module (sha256:...), resolved from SSM /twr/<env>/images at dispatch by tf-env.sh or the workflow (D15). Never read from SSM by Terraform, so the plan shows what runs."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for d in values(var.image_digests) : can(regex("^sha256:[0-9a-f]{64}$", d))])
    error_message = "Each digest is sha256:<64 hex characters>."
  }
}

variable "service_image_overrides" {
  description = "Per service (seat-inventory, checkout, ...), a digest that wins over image_digests for the service's own image, never its migration task. Set only by session.sh's first stage on a session that is already up: the running services stay on their current images, instead of being destroyed or rolled ahead of the migrations (D23). Empty otherwise."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for d in values(var.service_image_overrides) : can(regex("^sha256:[0-9a-f]{64}$", d))])
    error_message = "Each override is sha256:<64 hex characters>."
  }
}

variable "capacity" {
  description = "FARGATE_SPOT (dev sessions) or FARGATE (the D7 mix: one on-demand task, Spot above it; the proof run)."
  type        = string
  default     = "FARGATE_SPOT"

  validation {
    condition     = contains(["FARGATE_SPOT", "FARGATE"], var.capacity)
    error_message = "capacity is FARGATE_SPOT or FARGATE."
  }
}

variable "desired_count" {
  description = "Tasks per service at start, and the autoscaling minimum."
  type        = number
  default     = 1
}

variable "scheduled_scaling" {
  description = <<-EOT
    Per service, scale-ups ahead of a known on-sale (D7): name => an at(...) schedule in UTC and
    the min and max capacity from then on. The concurrency proof raises seat-inventory and
    checkout a few minutes before the run starts, e.g.
      -var 'scheduled_scaling={"seat-inventory":{"onsale":{"schedule":"at(2026-12-02T10:00:00)","min_capacity":2,"max_capacity":4}}}'
    Empty, the default: target tracking alone.
  EOT
  type = map(map(object({
    schedule     = string
    min_capacity = number
    max_capacity = number
  })))
  default = {}
}

variable "task_size" {
  description = "Per service: feature (0.25 vCPU) or proof (0.5 vCPU), 1 GB either way (D7). Unlisted services run feature."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for v in values(var.task_size) : contains(["feature", "proof"], v)])
    error_message = "task_size values are feature or proof."
  }
}

variable "enable_db" {
  description = "RDS Postgres and the per-service login secrets (D9, D13). ~$0.019/h; about 10 minutes to create."
  type        = bool
  default     = false
}

variable "enable_saga" {
  description = "The checkout saga: the state machine (on the CMK, D11) and its EventBridge connection (Cognito client_credentials, ticketing/ops; D5, D13). No hourly charge: $0.025 per 1,000 state transitions, the connection's secret $0.40/month prorated. Its HTTP steps need the edge and the services up to do anything."
  type        = bool
  default     = false
}

variable "enable_cache" {
  description = "Valkey for the waiting room's queue (D8). ~$0.014/h."
  type        = bool
  default     = false
}

variable "postgres_version" {
  description = "Postgres major.minor (D9). The services' Testcontainers image runs the same major."
  type        = string
  default     = "18.6"
}

variable "valkey_version" {
  description = "Valkey major.minor (D8)."
  type        = string
  default     = "9.1"
}

variable "db_secret_version" {
  description = "Version of the per-service DB passwords. Bump to rotate: bump, migrate, redeploy in one session.sh run (D13, D23)."
  type        = number
  default     = 1
}

variable "drill_environment" {
  description = <<-EOT
    Failure drills: extra environment per service, merged over its own, limited to the test
    knobs listed in the validation. The refund drill (runbook-checkout-saga.md, The Refund Path):
      -var 'drill_environment={"seat-inventory":{"SEAT_INVENTORY_HOLD_DURATION":"PT10S"},"checkout":{"PAYMENT_GATEWAY_LATENCY":"PT15S"}}'
    Empty, the default, is production behaviour. Applying it redeploys the services it names.
  EOT
  type        = map(map(string))
  default     = {}

  # An allowlist, so a drill can never replace a URL, a secret reference or a feature switch.
  validation {
    condition = alltrue(flatten([for service, vars in var.drill_environment : [
      for name in keys(vars) : (contains(lookup({
        seat-inventory = ["SEAT_INVENTORY_HOLD_DURATION"]
        checkout       = ["PAYMENT_GATEWAY_LATENCY", "PAYMENT_GATEWAY_DECLINE_RATE", "PAYMENT_GATEWAY_ERROR_RATE"]
      }, service, []), name))
    ]]))
    error_message = "Drill knobs only: seat-inventory SEAT_INVENTORY_HOLD_DURATION; checkout PAYMENT_GATEWAY_LATENCY, _DECLINE_RATE, _ERROR_RATE."
  }
}


variable "github_repository" {
  description = "owner/name of this repository; alarm descriptions link its docs/runbook-alarms.md. Public, so committable (as in foundation)."
  type        = string
  default     = "daliborjelicanin/ticket-waiting-room-aws"
}
