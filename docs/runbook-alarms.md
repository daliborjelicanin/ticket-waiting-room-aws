# Runbook: Alarms

Every alarm on `ops-alarms` links one section of this page (D16). An alarm exists only if a
human has to *do* something when it fires, so each section says what it means, where to look,
and what to do. Recoveries are sent to the same address (`ok_actions`), so an alarm that
clears on its own still leaves a pair of emails behind.

The **foundation** alarms (`infra/modules/observability`) run even with no session up; with
nothing running they stay `OK`, because every one of them treats missing data as not breaching.
The **session** alarms (`infra/modules/session-alarms`: ALB 5xx, unhealthy targets, no running
task) exist only while a session runs. They are created with their actions **off** and armed by
`session.sh up` once every one has settled to OK after the smoke test: a new alarm is evaluated
over minutes before its metric existed, and would otherwise email a false ALARM at every
session start. The saga's alert, `saga-needs-human`, is a foundation alarm on a
metric the state machine itself publishes just before a human Fail state.

**Proving delivery** (slice 5, D16): `infra/scripts/alarm-drill.sh dlq|consumer|saga` forces
each symptom and restores it. The proof is the pair of emails (ALARM, then OK) in the inbox,
not the alarm's state: a topic whose key does not let CloudWatch publish shows ALARM and
delivers nothing (D11).

Where to look, for all of them:

- **Dashboard** `twr-dev` (CloudWatch → Dashboards).
- **Saved queries** under `twr-dev/` (CloudWatch → Logs Insights → Saved queries):
  `service-errors`, `admission-publish-failures`, `lambda-cold-starts`,
  `lambda-record-failures`, `hold-cleanup-runs`, `socket-handshake-failures`.

## A DLQ is not empty

**Means:** a message gave up. Its consumer failed it `maxReceiveCount` times (3 behind a
service, 5 behind a Lambda), or, for `…-to-…-dlq`, SNS could not deliver it to the queue at all.
Nothing retries it any more.

**Look:** the consumer's errors around the time the message first arrived. For a service, the
`service-errors` query on that service's group; for a Lambda, `lambda-record-failures`. Then
read the message itself without consuming it for good:

```bash
aws sqs receive-message --queue-url <dlq-url> --max-number-of-messages 10 \
  --message-attribute-names All --visibility-timeout 30
```

**Do:** fix the cause first. Replaying into a consumer that still fails just returns the
message to the DLQ. Then:

| DLQ | Replay | Why it is safe, or not |
|---|---|---|
| `ticket-issuance-dlq` | redrive | issuance is idempotent on `UNIQUE (order_id, seat_id)` |
| `qr-generation-dlq` | redrive | the key is derived from the ticket id; a replay rewrites the same bytes |
| `purchase-confirmed-notifications-dlq` | redrive | the buyer may get the email twice, never zero times |
| `queue-admissions-dlq` | usually **drop** | the frame carries `admissionExpiresAt`; once past, the buyer has already fallen back to polling, and a late "you're in" is wrong |
| `purchase-confirmed-to-purchase-confirmed-notifications-dlq` | **re-publish** to the topic | SNS failed to deliver, so there is no source queue to redrive to. Fix the queue policy or the key grant first (D11): this DLQ is what both look like when they are wrong |

Redrive moves every message back to the queue it came from:

```bash
aws sqs start-message-move-task --source-arn <dlq-arn>
aws sqs list-message-move-tasks --source-arn <dlq-arn>   # progress
```

The alarm clears once the DLQ is empty again.

## A queue is stuck

**Means:** the oldest message on a main queue is older than three times its visibility
timeout, so its consumer has stopped taking messages, long before anything reaches the DLQ.
The timeouts are derived in `modules/messaging` (qr-generation 360 s, queue-admissions 180 s,
purchase-confirmed-notifications 120 s, ticket-issuance 30 s).

**Look:**

- **Behind a Lambda** (`qr-generation`, `queue-admissions`): is the event source mapping
  `Enabled`? A teardown once left one disabled for a whole slice (retro §3).
  `aws lambda list-event-source-mappings --function-name <function> --query 'EventSourceMappings[].State'`.
  Then `lambda-record-failures` and the function's throttles on the dashboard.
- **Behind a service** (`ticket-issuance`, `purchase-confirmed-notifications`): is the task
  running? With no session up, nothing consumes these queues. A message sent to them outside a
  session (a manual test) will trip this alarm, and that is a correct alarm.

**Do:** restart what stopped: re-enable the mapping, or bring the service up. The backlog drains
on its own, and the alarm clears when the oldest message is young again.

## A Lambda: errors or throttles

**Means:** one of the three functions reported `Errors + Throttles > 0` over five minutes.

- `hold-cleanup` failing: expired holds are not being reclaimed, so those seats stay `HELD` and
  unsellable. Worse, TTL is not a fallback here: when it fires on a `HELD` seat (lazily, within
  about 48 hours) it deletes **the whole seat item**, so a long cleanup outage loses seats from
  the event (`runbook-hold-cleanup.md`). This one is urgent during a sale.
- `qr-generation` failing: tickets are issued without a QR. The messages retry, then go to the
  DLQ.
- `queue-notifier` failing or throttled: admitted buyers are not told over the socket. They
  fall back to polling, which is the stampede the socket exists to prevent.

**Look:** `lambda-record-failures` for per-record failures (these are reported, not thrown, so
they do not count as `Errors`; a function error means the handler itself threw or timed out).
`lambda-cold-starts` for `initTimeouts`: the 10 s INIT limit was hit once on a first deploy
(2026-11-16, `qr-generation`, 9 999 ms).

**Do:** a throttle at the account's concurrency limit means a burst bigger than the account
allows, which is a capacity decision, not a bug. An error is a bug or a permission. Check the
function's role against `modules/iam/lambda.tf` before changing code: most Phase 1 Lambda
failures were permissions (retro §4).

## Admission publish failures

**Means:** `waiting-room-service` admitted tokens in Redis and then failed to put the admission
on `queue-admissions`. It counts the failure and carries on rather than undoing the admission,
so the buyer **holds a place they were never told about** and learns of it only by polling.

**Look:** `admission-publish-failures`: each line names the event and how many tokens were
admitted. The exception that follows says why: usually the role's `sqs:SendMessage` or the
key's `kms:GenerateDataKey` (D11).

**Do:** fix the permission, or the queue. Admissions already made are not re-sent; their buyers
are served by the REST poll until their admission expires. Record the count if it was during a
load test: those buyers are part of the run's numbers.

## The saga needs a human

**Means:** a checkout saga ended in one of the four Fail states that are a person's job:
`RefundFailed`, `PaidButNotConfirmed`, `PaidButNotIssued` or `CompensationFailed`. In each the
customer's money moved and the purchase did not complete cleanly. The other four Fail states
(`SeatUnavailable`, `PaymentFailed`, `PurchaseRefunded`, `NotAdmitted`) are ordinary outcomes
of a race and never send this. The state machine's `NeedsHuman*` states publish
`SagaNeedsHuman` (namespace `TicketWaitingRoom/Saga`) just before those four, because a
CMK-encrypted execution's error reaches neither EventBridge nor the logs. The metric's
`FailState` dimension says which state it was.

**Look:** Step Functions → `twr-dev-checkout-saga` → executions with status *Failed* around the
alarm's time: the last state entered and its error. `runbook-checkout-saga.md`'s failure table says, per state, what
the customer has and what not to do (above all: never release a seat blind after a capture).

**Do:** per that table. `RefundFailed`: retry `POST /orders/{id}/refund` under a new key, the
money is still taken. `PaidButNotConfirmed`: read the seat; SOLD under this hold means resume
issuance, otherwise refund. `PaidButNotIssued`: replay issuance, never refund or re-charge. The
reconciliation (`infra/scripts/reconcile.sh`) lists any refund still owed as a warning.

## A service answers 5xx

**Means:** more than 1% of the ALB's requests were answered 5xx by a target, for three of five
minutes. A service is failing requests it accepted (an exception, a dependency down, a pool
exhausted), not refusing them (that is a 4xx and expected under a race).

**Look:** the dashboard's latency and charge widgets for which endpoint; `service-errors` for
the exception. A 5xx burst during a load test that tracks the gateway latency setting is the
pool, not a bug (`runbook-load-test.md`).

**Do:** fix the cause; the saga retries its own calls, so purchases in flight usually recover.
Note the window in the run's results if it overlapped a measurement.

## A service is unhealthy or has no task

**Means:** one of two alarms per service. *Unhealthy:* the ALB has failed a target's readiness
check for five minutes (a crash loop, or a dependency the readiness group checks is down).
*No task:* the service has had no running task for five minutes, such as a Spot interruption
ECS has not replaced, an image that will not start, or a task that cannot pull its secret. It
reads ECS's free per-service `CPUUtilization`, which every running task reports each minute;
Container Insights stays off (D7), so "running fewer than desired" with at least one task up is
not alarmed. `notification` has no target group, so this is the alarm that sees it stop.

**Look:** ECS → cluster `twr-dev` → the service → *Events* (the last lines say why tasks stop),
then the stopped task's *Stopped reason* and its log stream.

**Do:** an image that fails to start: roll back with `session.yml` and the previous digest from
the last good run's summary. Capacity: FARGATE_SPOT was unavailable; run the session with
`-var capacity=FARGATE`. A secret or role error: check `modules/iam/ecs.tf` for that service.
