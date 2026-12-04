# 0006. Let Terraform deploy the services, in stages driven by one script

- Status: accepted
- Date: 2026-12-03
- Plan entry: D23 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

Somebody has to own the ECS task definitions. In long-lived fleets the usual split is CI
registering a new revision and calling `ecs update-service` (or ecspresso, or CodeDeploy), with
Terraform ignoring `task_definition`. That keeps deploys small and fast.

This project is different on two counts. The session stack is created from nothing at almost
every deploy, so there is no long-lived service to update. And the Phase 1 retro's main lesson
was values drifting between two places, which is exactly what two owners of one task definition
produce. A further constraint: the services must come up in an order. Seat-inventory's
idempotent confirm must be live before the saga can refund, and the migrations must run after
the database exists but before checkout and issuance start (ADR 0004).

## Decision drivers

- One owner of the task definition, with images referenced by digest.
- The order is code, visible in each stage's plan, not memory.
- No `local-exec`: invisible in the plan, unretried, and running on whichever machine applies.
- The same order whether the owner runs it or CI does.

## Considered options

1. CI registers task definitions and updates services; Terraform ignores them.
2. One `terraform apply` with `local-exec` provisioners for the migrations.
3. **`infra/scripts/session.sh up`:** apply data, edge, saga and seat-inventory; run
   `migrate.sh` for each database; apply every service; then a smoke test and arming the session
   alarms. `session.yml` and the reaper wrap the same script.

## Decision outcome

Chosen option: **3**, because Terraform then owns every value of a task definition and the order
lives in one place. Images come from SSM (`/twr/<env>/images/*`, written by `images.yml`) as a
digest map; a rollback is a re-run with the previous digest as a workflow input.

### Consequences

- Good: a cold full session comes up in the right order every time (about 18 minutes), and a
  failed migration stops the deploy.
- Good: rollback by digest is exercised (slice 4).
- Bad: a re-run on a session that is already up initially destroyed the running services until
  stage 3. `session.sh` now holds the running services on their current digests during stage 1
  (`service_image_overrides`, found 2026-12-01).
- Bad: `destroy` plans the current config first, with the defaults, and the provider refused a
  capacity change on that plan, so a session applied with `capacity=FARGATE` could not be
  destroyed or reaped without repeating its variables. `down` destroys with `-refresh=false`
  (found 2026-12-02).
- Bad: a circuit-breaker rollback leaves Terraform state ahead of the service. The documented
  response is to re-run with the previous digest, not to refresh the drift away.
- In Phase 3, Argo CD takes over deploys, which is where the CI-owned split becomes right.

### Confirmation

- `infra/scripts/session.sh`; `.github/workflows/session.yml` green from a cold session stack.
- The proof session of 2026-12-02: one cold `up` and three re-applies, each ending `SMOKE: ok` and
  `armed 10 session alarms`.

## Pros and cons of the options

### Option 1: CI owns task definitions

- Good: fast, small deploys; the common pattern.
- Bad: two owners of one resource, on a stack rebuilt from nothing each time; drift by design.

### Option 2: `local-exec` migrations

- Good: one command.
- Bad: invisible in the plan, not retried, runs wherever Terraform runs, and the order inside one
  graph is fragile.

## More information

- `docs/runbook-session.md`; `infra/scripts/migrate.sh`, `smoke.sh`, `image-digests.sh`,
  `session-reap.sh`.
