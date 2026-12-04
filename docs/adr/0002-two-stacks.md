# 0002. Split the infrastructure into a standing foundation stack and an hourly session stack

- Status: accepted
- Date: 2026-12-03
- Plan entry: retro §1 and D2 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

The project runs on a personal budget of about $20 for the whole phase. Most of the
architecture is free or nearly free when idle (DynamoDB on demand, SQS, Lambda, Cognito, IAM),
but a few pieces bill by the hour whether used or not: the NAT Gateway, the ALB, RDS, Valkey,
the WAF and the Fargate tasks. Phase 1 created and destroyed those by hand, and its retro found
the main failure was values drifting between the two halves: an id copied from one console into
another, a name typed twice.

## Decision drivers

- Hourly resources exist only while a proof runs, and come back identically each time.
- Values cross from the standing part to the hourly part by reference, never by hand.
- Ids that the outside world holds (the REST API's invoke URL, the Cognito pool, the queue
  URLs) do not change between sessions.

## Considered options

1. One stack, with toggles for the hourly pieces.
2. **Two root stacks:** `foundation` (applied once, standing cost about $2.5–3/month) and
   `session` (applied at the start of a proof, destroyed at its end), with the rule *a resource
   that references a session value lives in session*.
3. Terraform workspaces over one configuration.

## Decision outcome

Chosen option: **2, two stacks**, because a destroy of the session can then never touch the
standing state, and the boundary between the two is a rule that decides every resource. Most
resources were placed by the rule alone. Foundation publishes what the session needs to SSM
(`/twr/<env>/foundation/*`), and the session reads it through data sources.

### Consequences

- Good: a full session (every service, RDS, Valkey, WAF, saga) comes up in about 18 minutes
  from nothing and goes down in about 15, with the account sweep confirming nothing billing by
  the hour (`scripts/teardown-sweep.sh`).
- Good: the two stacks get different CI roles (ADR 0005). The one that runs unattended, session,
  cannot write IAM.
- Bad: some resources split awkwardly across the line. The REST API and its methods are
  foundation, but the VPC-link integration holds the session ALB's ARN, so the integration,
  deployment and stage are session (D5).
- Bad: the order inside the session stack does not fit one `apply` (ADR 0006).

### Confirmation

- `infra/live/foundation` and `infra/live/session`, each with its own state object in the one
  versioned bucket (`use_lockfile`).
- Slice 5's proof session, 2026-12-02: up, three re-applies, down; 75 resources destroyed, sweep
  clean.

## Pros and cons of the options

### Option 1: one stack with toggles

- Good: one state, no published parameters.
- Bad: every session apply plans the standing resources too, and a mistaken destroy takes the
  Cognito pool and the tables with it.

### Option 3: workspaces

- Good: one configuration.
- Bad: the two halves are not the same configuration with different values; they are different
  resources. Workspaces would hide that behind conditionals.

## More information

- Plan §2 *What lives where*; `docs/runbook-session.md`; `infra/scripts/session.sh`.
