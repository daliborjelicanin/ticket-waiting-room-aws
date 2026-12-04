# ticket-waiting-room

A Ticketmaster-style waiting room and high-demand ticket sale, built on AWS to demonstrate
one thing properly: **concurrency correctness under load**: atomic seat locking, a fair
distributed queue, and a saga-based checkout, on real infrastructure, with the proof
measured rather than asserted.

> **200 buyers race 10 seats through the whole stack → exactly 10 win, 190 lose, 0 errors.**
> **50 admitted buyers race 10 seats through the full purchase saga → 10 sales, 40 stopped at
> the hold with nothing charged, and in the data stores:**
> `seats SOLD = orders PAID = payments CAPTURED = tickets : 10 = 10 = 10 = 10`: **0 double-sold seats.**
>
> Java 26 · Spring Boot 4.1 · ~25 AWS services · Terraform (2 stacks, 24 modules) · GitHub
> Actions with OIDC · built by hand first, then rebuilt as code

![ticket-waiting-room on AWS](docs/diagrams/architecture.png)

The picture is the system as built in Terraform. The dashed orange boxes are the *session*
stack, created from nothing for each proof and destroyed after it; everything else is the
standing *foundation*. The full architecture (topology, the purchase sequence, the saga state
machine, the seat lifecycle, the async edges, identity) is in
[`docs/architecture.md`](docs/architecture.md), and each module has an `ARCHITECTURE.md`
beside its code.

## How it was built

| Phase | What | Write-up |
|---|---|---|
| **1. By hand** | every AWS component built once in the console, verified, documented as a runbook, torn down. Whole phase under $5 | [`phase1-plan.md`](docs/phase1-plan.md), [`phase1-retro.md`](docs/phase1-retro.md), [`docs/runbook-*.md`](docs/) |
| **2. Terraform** | the same system as infrastructure-as-code: own VPC, internal ALB, one database role per service, CI/CD with OIDC, the proof re-run on the rebuilt stack | [`phase2-plan.md`](docs/phase2-plan.md) (decisions D1–D27), [`phase2-retro.md`](docs/phase2-retro.md), [ADRs](docs/adr/) |
| **3. EKS** *(next)* | the same system on Kubernetes. The seams are already built: replacing one module and one IAM input is the whole platform change | [ADR 0008](docs/adr/0008-phase-3-seams.md), [`infra/live/eks/`](infra/live/eks/README.md) |

## The proof

Every concurrency mechanism was first proven locally against real infrastructure in Docker
(Testcontainers: LocalStack DynamoDB, Redis, Postgres), then on AWS behind the real edge, and
finally under load through the whole stack with k6 ([`load-test/`](load-test/),
[`docs/runbook-proof-session.md`](docs/runbook-proof-session.md)). The numbers below are from
the Terraform-built stack, 2026-12-02: tasks at 0.5 vCPU / 1 GB, Fargate with one on-demand
task and Spot above it.

**Scenario A: the seat race.** 200 virtual users, released at once, each trying to hold one
of 10 seats through WAF → API Gateway → VPC link → internal ALB → JWT verification →
DynamoDB's conditional write.

| Tasks | Won / lost / unexpected | Winners p50 / p99 | Losers p50 / p99 |
|---|---|---|---|
| 1 | **10 / 190 / 0** | 457 / 892 ms | 2351 / 3839 ms |
| 2, in two AZs | **10 / 190 / 0** | 401 / 575 ms | **703 / 1366 ms** |

**What the second task taught:** a lost race costs as much as a won one. The conditional
write fails at DynamoDB in milliseconds, but by then the request has already queued for a
thread on one 0.5-vCPU task. A second task in a second AZ cut the losers' p99 2.8×, and the
winners' too. **The lock was never the slow part; capacity was**, and the waiting room's
admission rate is what bounds it. (Phase 1, hand-built on one 0.25-vCPU task, had losers'
p99 at 5.0 s. DynamoDB's own `ConditionalCheckFailedRequests` agreed with the service's
count of lost races, 662 against 660 plus two deliberate warm-up losses: two independent
sources, one number.)

**Scenario B: the full purchase, contended.** 50 buyers, each a real Cognito identity
(the queue allows one place per identity), join the waiting room, are admitted in batches,
and race `POST /purchase` for 10 seats. Each purchase is a Step Functions saga: admission
check → hold → order → charge → confirm → issue ticket → notify.

| Admitted | Won / lost / unsettled | Accepted (202) p99 | End to end p99 |
|---|---|---|---|
| 50 | **10 / 40 / 0** | 218 ms | 7.2 s |

The 40 losers reached the hold, lost the conditional write, and the saga stopped: no order
row, no charge, no ticket, no mail. Nothing needed compensating because nothing had been
taken. The **reconciliation task**, a one-off ECS task that logs in with a read-only database
role and runs before every teardown, checked DynamoDB and both Postgres databases:

```
seats SOLD = orders PAID = payments CAPTURED = tickets :  10 = 10 = 10 = 10
seats with two PAID orders   (must be 0): 0
seats with two tickets       (must be 0): 0
CAPTURED on a non-PAID order (must be 0): 0
orders with two live payments(must be 0): 0
RESULT: 0 double-sold seats
```

**What the proof covers, and what it does not.** It proves *correctness* under contention:
every buyer racing the same few seats is the worst case for a lock. It is not a capacity test
of the queue at on-sale scale (hundreds of thousands waiting); the waiting room bounds the
checkout load by its admission rate, so that is the number that would be tuned next.

## The concurrency, mechanism by mechanism

Each guarantee lives in a *data-store primitive*, never in application code, so it holds
against every writer, including ones that do not exist yet.

| Guarantee | Mechanism | Proven locally | Proven on AWS |
|---|---|---|---|
| **A seat is held by exactly one buyer** | DynamoDB `UpdateItem` with `ConditionExpression status = AVAILABLE`; one item, no lock, no read-modify-write window. TTL on the hold, plus a scheduled cleanup Lambda that reclaims expired holds with the same guarded write | `SeatHoldConcurrencyIT`: 100 virtual threads on one seat → 1 winner | 30 concurrent holds → 1×201, 29×409; 200 on 10 seats → 10 (load test, both phases) |
| **First in, first admitted** | Redis (Valkey) sorted set scored by an `INCR` ticket number (wall-clock scores tie and fall back to ordering by token UUID), `ZPOPMIN` admission, one place per identity via `HSETNX`, each operation a single Lua script | `WaitingRoomFairnessIT`: 100 concurrent joins → 100 distinct contiguous places, admission order = join order | same result on ElastiCache over a real network; 50 identities joining 50× each → 50 places |
| **Only an admitted buyer can buy** | the saga's first state asks the waiting room whether the buyer holds an unexpired pass, and fails `NotAdmitted` before holding anything | admissions endpoint tests | purchase race: every buyer admitted first |
| **An order is charged once** | Postgres: unique idempotency key on orders and payments, and the partial unique index `ux_payments_one_live_per_order` allowing one PENDING-or-CAPTURED payment per order. The gateway is called *between* two transactions, never inside one | `CheckoutConcurrencyIT`: 50 charges with distinct keys → 1 CAPTURED, gateway invoked once | 50 concurrent charges → 1×200, 49×409, exactly one CAPTURED row |
| **A ticket is issued once, however many times the message arrives** | `UNIQUE (order_id, seat_id)` on `tickets`; the SQS consumer deletes only after the handler returns, so redelivery is ordinary and the constraint absorbs it | `TicketIssuanceIT`: 20 concurrent deliveries → 1 ticket | 21 duplicate deliveries, 20 in two concurrent batches → 1 ticket, `issued_at` unchanged |
| **Checkout never strands a seat, or keeps money for one it could not sell** | Step Functions saga with explicit compensation: a declined payment is HTTP 200, so compensation hangs off a `Choice`, not a `Catch`. After capture the compensation is a full refund, taken only when the seat inventory *definitively* refuses the confirm (a 404, never a timeout). The confirm is idempotent on the winning hold, so a lost response can never look like a refusal. A partial unique index allows one live refund per payment. Each failure that needs a person publishes `SagaNeedsHuman` and emails | 100 concurrent confirms of one hold → 1 write, 99 replays; 50 concurrent refunds → 1 SUCCEEDED, gateway asked once; contract tests pin the 404-only refund route | happy path SOLD; declined → seat AVAILABLE, order FAILED; 40 concurrent losers → all `SeatUnavailable`; a `RefundFailed` purchase → alarm email |
| **A QR is rendered once per ticket, by construction** | S3 key derived from the ticket id, pure renderer: a redelivery rewrites identical bytes, no guard needed | `QrGenerationIT` | yes |

The full argument for each is in the module's `ARCHITECTURE.md`; the design decisions that
must not be undone are listed in [`CLAUDE.md`](CLAUDE.md).

## Why each service exists

Every AWS service earns its place by solving a problem in this system; none is here for coverage.

| Service | The problem it solves here | Runbook |
|---|---|---|
| **DynamoDB** | seat state under extreme contention: one item, conditional writes, TTL | [seat-inventory](docs/runbook-seat-inventory.md) |
| **ElastiCache (Valkey)** | queue order needs a totally ordered atomic counter: sorted sets, `INCR`, `ZPOPMIN`, Lua | [waiting-room-redis](docs/runbook-waiting-room-redis.md) |
| **RDS Postgres** | orders, payments, tickets need invariants that span rows and involve money, declared as constraints. One DML-only login role per service, so a service cannot alter its schema or open the other service's database | [checkout-rds](docs/runbook-checkout-rds.md), [session-data](docs/runbook-session-data.md) |
| **Step Functions** | the checkout saga with visible, retried, compensated steps | [checkout-saga](docs/runbook-checkout-saga.md) |
| **SQS** | decouples payment from ticket issuance; at-least-once, DLQs, redrive | [ticket-issuance](docs/runbook-ticket-issuance.md) |
| **SNS** | one purchase event, two independent subscribers (email, the notification queue) | [notifications](docs/runbook-notifications.md) |
| **EventBridge Scheduler** | reclaiming expired holds: TTL alone is lazy | [hold-cleanup](docs/runbook-hold-cleanup.md) |
| **Lambda** | three container-image functions on JDK 26: hold cleanup, QR rendering, the WebSocket admission notifier. No Spring, no HTTP stacks, cold start measured | [hold-cleanup](docs/runbook-hold-cleanup.md), [qr-generation](docs/runbook-qr-generation.md), [websocket-queue](docs/runbook-websocket-queue.md) |
| **ECS Fargate + ECR** | one ARM64 task per bounded context, on-demand base plus Spot, images deployed by digest | [ecs-fargate](docs/runbook-ecs-fargate.md), [ecr-packaging](docs/runbook-ecr-packaging.md) |
| **API Gateway REST + internal ALB** | one stable edge; the ALB is private and reachable only through a VPC link, so nothing bypasses WAF; the purchase route starts the saga directly, no Lambda | [alb-apigateway](docs/runbook-alb-apigateway.md), [session-edge](docs/runbook-session-edge.md) |
| **API Gateway WebSocket** | live admission push; `$connect`/`$disconnect` are service integrations straight onto DynamoDB, because a Lambda there buys only a cold start on the one path a door-open hits hardest | [websocket-queue](docs/runbook-websocket-queue.md) |
| **VPC, NAT, gateway endpoints** | three subnet tiers, databases with no route out, S3 and DynamoDB traffic off the NAT | [session-edge](docs/runbook-session-edge.md) |
| **Cognito** | buyers must be identities: a per-account limit is unenforceable without one. Every service verifies the JWT itself (`token_use = access`, so an ID token is never an API credential); the saga uses an M2M client | [cognito-auth](docs/runbook-cognito-auth.md) |
| **WAF** | anti-scalping on queue join and `POST /purchase`: per-IP flood guard, per-token credential guard, Bot Control, anonymous-IP list. Each rule proven by targeted requests read back from the WAF logs | [waf](docs/runbook-waf.md) |
| **S3** | QR objects served by presigned URL, never proxied through a small task | [qr-generation](docs/runbook-qr-generation.md) |
| **CloudWatch + X-Ray** | metrics and traces over OTLP to an ADOT sidecar; one purchase is one trace across API Gateway, the saga's calls, SQS and the consumers. Alarms are proven by the ALARM and OK *emails* arriving, not by their state | [observability](docs/runbook-observability.md), [alarms](docs/runbook-alarms.md) |
| **KMS, Secrets Manager, IAM** | one customer key for RDS, S3, SQS, SNS and the saga; database credentials in secrets; one least-privilege role per service | throughout |
| **CloudTrail, GuardDuty, Budgets** | the account baseline: security findings and spend alerts by email | [phase2-plan.md](docs/phase2-plan.md) D16, D17 |

## Infrastructure and delivery

- **Two stacks** ([ADR 0002](docs/adr/0002-two-stacks.md)). `foundation` stands (about
  $2.5–3/month): DynamoDB, queues, the saga's dependencies, Cognito, KMS, the audit baseline.
  `session` is everything that bills by the hour: VPC tiers, NAT, ALB, RDS, Valkey, WAF,
  the services. `infra/scripts/session.sh up` builds it from nothing in about 18 minutes in the
  right order (data, edge, saga, the database migrations as one-off tasks, then the services);
  `down` runs the reconciliation, destroys it in about 15, and sweeps the account for anything
  still billing.
- **Nothing runs while nobody is working.** `session.sh up` records an expiry, and an hourly
  GitHub Actions reaper destroys any session past it.
- **CI cannot escalate unattended** ([ADR 0005](docs/adr/0005-four-ci-roles.md)). GitHub
  Actions assumes one of four roles over OIDC, with no static keys. Pull requests get a plan
  summary and an Infracost comment; IAM changes only through the reviewed, approved foundation
  apply; a nightly job plans for drift. Images are built only for the modules a change touches,
  with attestations.
- **The defaults that are the design are tested.** 24 modules, 19 with plan-only tests against
  a mocked provider, each guard proven by breaking its line once. `terraform fmt`, tflint, trivy
  and actionlint run on every PR, and gitleaks on every commit.

## What it cost

- **Phase 1:** under $5 for the whole phase. A full hand-built session was about
  $0.10–0.15/hour.
- **Phase 2:** planned at about $15–17 against a $20 budget, with standing cost around
  $2.5–3/month. A full Terraform session is about $0.25–0.35/hour (the proof run, with ten
  tasks and WAF Bot Control, about $0.45/hour). Infracost prices the session at $155/month if
  it were left running, which is why it never is.
- Prices were read from the pricing pages or the Price List API at the time of each slice and
  are in the runbooks' *What It Cost* sections and the Phase 2 plan §6.

## Repository map

| Path | What |
|---|---|
| `waiting-room-service`, `seat-inventory-service`, `checkout-payment-service`, `ticket-issuance-service`, `notification-service` | one Spring Boot 4.1 service per bounded context; Flyway-owned schemas; Lua scripts beside the queue code |
| `hold-cleanup-lambda`, `qr-generation-lambda`, `queue-socket-lambda` | plain Java Lambdas as container images on JDK 26, HTTP stacks stripped for the 10 s INIT budget |
| `reconciliation-task` | the cross-store invariant check, run before every teardown; exits 0, 1 (violated) or 2 |
| `common` | shared contracts (events, the DynamoDB attribute names, the QR key) and the SQS consumer loop, framework-free because the Lambdas share it |
| `security-starter`, `observability-starter`, `migration-starter` | Spring Boot starters: JWT resource server; OTLP export and X-Ray propagation; the `migrate` profile that creates each service's database role and runs Flyway as a one-off task |
| `infra/` | Terraform: `live/foundation`, `live/session`, 24 modules, the session and proof scripts; see [`infra/README.md`](infra/README.md) |
| `.github/workflows/` | `ci`, `images`, `terraform`, `drift`, `session`, `session-reaper` |
| `load-test/` | the k6 scenarios, the test-user and token scripts, the WAF proof |
| `docs/` | `architecture.md`, both phases' plans and retros, ADRs, one runbook per AWS slice |

## Building and running

```bash
./gradlew build                                   # every module, 230+ tests, Testcontainers ITs included
./gradlew :seat-inventory-service:bootRun         # a service locally: no AWS needed for the waiting room
                                                  # (logging publisher) or the notification service (logging sender)
```

Requirements: a JDK to launch Gradle (the JDK 26 toolchain is auto-provisioned), Docker for
the integration tests.

On AWS, with an account bootstrapped as in [`infra/README.md`](infra/README.md):

```bash
source infra/scripts/tf-env.sh                    # point the shell at the account
infra/scripts/session.sh up                       # the session stack, migrations, services, smoke test
infra/scripts/session.sh down                     # reconcile, destroy, sweep
```

## Simplifications, on purpose

- **A mock payment gateway**, behind the same `PaymentGateway` interface a real provider would
  implement. The idempotency, the two-transaction charge and the refund logic are real.
- **SES sandbox**, so confirmation mail reaches only verified addresses. A duplicate delivery
  sends a duplicate mail, recorded as a conscious omission.
- **No custom domain** ([D20](docs/phase2-plan.md)): no Route 53, ACM or DKIM, which leaves
  the API on its `execute-api` host and the ALB without TLS inside the VPC. Deferred to keep the
  budget margin.
- **No frontend.** The proof is the API; CloudFront had nothing to serve.
- **One region, one NAT Gateway** in one AZ, sized for a proof session rather than an on-sale.

## Open work and what comes next

Known and written down, not forgotten:

- **The WebSocket `$connect` is unauthenticated.** It is throttled, but anyone can open a
  socket under any queue token. The fix, a single-use connect ticket written transactionally
  at `$connect`, is designed in [ADR 0007](docs/adr/0007-websocket-connect-tickets.md) and not
  built.
- **EKS (Phase 3).** The modules are already compute-agnostic: moving to Kubernetes replaces
  one module (`ecs-service`) and switches the task roles to Pod Identity with one input. That is
  built and tested; the EKS root itself is a sketch ([ADR 0008](docs/adr/0008-phase-3-seams.md),
  [`infra/live/eks/`](infra/live/eks/README.md)).
- **Server-side p99** on the dashboard (the collector exports statistic sets, not percentiles;
  k6's client-side p99 stands), and the **JDK AOT cache on Fargate** (a third faster locally,
  [`spike-aot-cache.md`](docs/spike-aot-cache.md); the arm64 build was not done).

The full list, with why each item was carried forward, is [`phase2-retro.md`](docs/phase2-retro.md) §3.

## License

[MIT](LICENSE)
