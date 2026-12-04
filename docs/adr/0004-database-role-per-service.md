# 0004. Give each service its own DML-only database role, and run migrations as a deploy step

- Status: accepted
- Date: 2026-12-03
- Plan entry: D9 and D10 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

`checkout-payment-service` and `ticket-issuance-service` are separate bounded contexts with
separate databases (`checkout`, `ticketing`) on one RDS instance, and deliberately no foreign
key between them. In Phase 1 both logged in as the RDS master user, and the `ticketing`
database was created by hand. A shared superuser made the separation a convention: checkout
could read, or drop, the tickets table. Each service also ran Flyway at start-up, so N tasks
starting together raced the same migration, and a failed migration crash-looped every task.

## Decision drivers

- The separation between the two contexts holds against every writer, enforced by Postgres,
  not by code.
- A running service cannot alter its schema.
- A failed migration stops the deploy before any service sees the schema.
- No hand-run SQL in a rebuild.

## Considered options

1. Keep the master user for the services, and migrate at start-up (Phase 1).
2. Per-service roles, created by hand once; migrate at start-up.
3. **A `migrate` Spring profile run as a one-off ECS task, as the master user, before the
   service is deployed:** it creates the database and the service's login role (password from
   the role's secret, reset on every run), runs Flyway, grants the role DML only, revokes
   `CONNECT` from `PUBLIC`, and exits 0 or 1. Services log in as their own role, Flyway off.

## Decision outcome

Chosen option: **3**, because it makes the boundary a database fact and the migration an ordered
deploy step. The shared part is `migration-starter`, a Spring Boot starter both services use;
the same image runs both ways, so the migration is always the code being deployed. `REVOKE
CONNECT … FROM PUBLIC` is the line that matters most: Postgres grants `CONNECT` to everyone by
default, and without it `checkout_app` could open `ticketing`.

### Consequences

- Good: `checkout_app` and `ticketing_app` can read and write their own tables and nothing
  else; DDL, the Flyway history and the other database are refused.
- Good: services scale to N tasks without racing a migration, and `session.sh` stops on a
  failed migration (ADR 0006).
- Good: the same mechanism gave the reconciliation task (D16) its read-only `reconcile_app`
  role in slice 5, with `SELECT` only on both databases.
- Bad: the migration task is the one place that runs as the master user, and it needs the
  master secret.
- Bad: one more task to run before each deploy. It takes about 70 s per database on Fargate.

### Confirmation

- `MigrateProfileIT` (Testcontainers): the profile run twice on a fresh Postgres, the second a
  no-op; the app role allowed DML, refused DDL, refused `CONNECT` to the other database; the
  reader role allowed `SELECT` only.
- `infra/scripts/db-probe.sh <checkout|ticketing>` against the live instance: the same checks,
  as the service's own role, through a throwaway task (slice 3).
- Every `session.sh up` on 2026-12-02: `migrate checkout: exit 0`, `migrate ticketing: exit 0`.

## Pros and cons of the options

### Option 1: master user, migrate at start-up

- Good: nothing to build.
- Bad: no boundary between the contexts; racing migrations; a failed migration is an outage.

### Option 2: hand-made roles

- Good: the boundary exists.
- Bad: a rebuild needs hand-run SQL again, and the grants drift from the schema as migrations
  add tables (default privileges must be set by the owner of the new tables).

## More information

- `migration-starter/ARCHITECTURE.md`; `infra/scripts/migrate.sh`; `docs/runbook-session-data.md`.
- Not chosen, with reasons in D9: RDS Proxy and IAM database authentication.
