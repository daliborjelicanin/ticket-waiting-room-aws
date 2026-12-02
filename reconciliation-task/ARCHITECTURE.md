# reconciliation-task

The project's invariant as a check every session ends with, not a script someone remembers
(D16): **seats SOLD in DynamoDB = orders PAID = captures still held = tickets**, per event, and
**0 double-sold**. A plain-Java one-off ECS task (no Spring: it runs once and exits), started by
`infra/scripts/reconcile.sh`, which `session.sh down` runs before the destroy. In production
this is the scheduled reconciliation a payment system runs to catch money taken without a
ticket.

```mermaid
sequenceDiagram
    autonumber
    participant S as session.sh down / reconcile.sh
    participant T as reconcile task (read-only)
    participant C as checkout database
    participant K as ticketing database
    participant D as seat table (DynamoDB)
    S->>T: run-task (app subnets, the migration's SG), wait
    T->>C: events with an order this session (or EVENT_IDS)
    loop each event
        T->>D: Query SOLD seats (strongly consistent, paged)
        T->>C: PAID orders, held captures, seats on two PAID orders, captures on the wrong order state, refunds owed
        T->>K: tickets, seats with two tickets
    end
    T->>C: orders with two live payments, payments refunded twice
    T-->>S: one line per event, RESULT, exit 0 / 1 / 2
    S->>S: destroy either way; a violation fails the run after it
```

- **Read-only by construction.** The task logs in as `reconcile_app`, which both migrations
  create and grant `SELECT` only (`migration-starter`, `migrate.reader-role`); it connects with
  `setReadOnly(true)` as well. Its task role may `dynamodb:Query` the seat table and nothing
  else (`modules/iam`). It never sees the master secret.
- **The verdict is pure.** `Verdict.of` decides from the counts alone, so every rule is a unit
  test. A refund owed and not completed (`RefundFailed`) is a warning, not a violation: the saga
  reaches it on purpose and pages a human for it.
- **Fresh event ids per run.** The seat table outlives sessions, the databases do not; an event
  id reused from an earlier session would count its SOLD seats against an empty ledger.

| Exit | Means |
|---|---|
| 0 | every event balances, nothing double-sold |
| 1 | an invariant is violated: the `VIOLATED` lines say which |
| 2 | the check could not run (configuration, a store unreachable) |

## Proof

`ReconciliationIT` applies checkout's and ticketing's real Flyway migrations to
`postgres:18-alpine` and writes rows the way the saga leaves them: a clean session holds; a seat
sold twice, and a capture without a ticket, are caught. `VerdictTest` covers each rule. Removing
the refund clause from the held-capture query fails `aCleanSessionHolds` (checked).
