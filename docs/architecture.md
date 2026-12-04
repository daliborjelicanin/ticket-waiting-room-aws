# Architecture Diagrams

The system-level picture. Every diagram here is drawn from the code as it actually
stands, not from the plan — where a box is planned rather than built it is marked and
named with the slice or phase that will build it (`phase1-plan.md`, `phase2-plan.md`).

Per-module diagrams, with the internals each service is actually responsible for:

| Module | Diagram | What it shows |
|---|---|---|
| `waiting-room-service` | [ARCHITECTURE.md](../waiting-room-service/ARCHITECTURE.md) | Redis keys, the three Lua scripts, the FIFO proof |
| `seat-inventory-service` | [ARCHITECTURE.md](../seat-inventory-service/ARCHITECTURE.md) | The DynamoDB item, every conditional write, the race |
| `checkout-payment-service` | [ARCHITECTURE.md](../checkout-payment-service/ARCHITECTURE.md) | Order/payment schema, transaction boundaries around the gateway |
| `ticket-issuance-service` | [ARCHITECTURE.md](../ticket-issuance-service/ARCHITECTURE.md) | SQS pump, duplicate-delivery path, QR handoff |
| `notification-service` | [ARCHITECTURE.md](../notification-service/ARCHITECTURE.md) | SNS fan-out, sender split, the duplicate-email tradeoff |
| `hold-cleanup-lambda` | [ARCHITECTURE.md](../hold-cleanup-lambda/ARCHITECTURE.md) | Scan → guarded reclaim, why TTL is not enough |
| `qr-generation-lambda` | [ARCHITECTURE.md](../qr-generation-lambda/ARCHITECTURE.md) | Bare-id message, deterministic key, partial batch failure |
| `queue-socket-lambda` | [ARCHITECTURE.md](../queue-socket-lambda/ARCHITECTURE.md) | The admission notifier, the GSI lookup, why the connect routes have no code |
| `security-starter` | [ARCHITECTURE.md](../security-starter/ARCHITECTURE.md) | The one filter chain every HTTP service runs; what a service declares, what it never has to |
| `observability-starter` | [ARCHITECTURE.md](../observability-starter/ARCHITECTURE.md) | OTLP into a collector sidecar → X-Ray + CloudWatch; what X-Ray needs that Boot does not know; every meter each service exports |
| `common` | [ARCHITECTURE.md](../common/ARCHITECTURE.md) | Who shares which contract, and what breaks when one drifts |

---

## 1. System topology

![ticket-waiting-room on AWS](diagrams/architecture.png)

*Official AWS icons, generated from [`diagrams/architecture.py`](diagrams/architecture.py)
— a mirror of the Mermaid below, which remains the source of truth. Regenerate after any
change here: `docker run --rm -v "$PWD:/out" gtramontina/diagrams:0.23.4 docs/diagrams/architecture.py`.*

**Phase 2: the same system as Terraform** (`infra/`, `docs/phase2-plan.md`). Every box below is
built and has run on AWS, in the proof session of 2026-12-02 last. Two stacks
([ADR 0002](adr/0002-two-stacks.md)): **foundation** stands (about $2.5–3 a month), and
**session** (marked *session*) is applied for a proof and destroyed after it, by `session.sh` or
from CI. *Not built:* the WebSocket connect ticket (D18, [ADR 0007](adr/0007-websocket-connect-tickets.md))
and the gate check-in (D19), both moved to Phase 3. `$connect` is still the unauthenticated,
throttled service integration Phase 1 built.

```mermaid
flowchart LR
    Browser["Browser / client"]
    COG["Cognito user pool<br/>buyers · M2M ticketing/ops"]

    subgraph edge["Regional edge"]
        WAF["WAF (session)<br/>buyer rules on queue join + purchase:<br/>flood-guard per IP · credential-guard per token<br/>Bot Control · anonymous IP · managed baseline"]
        APIGW["API Gateway REST · REGIONAL<br/>stage dev (session)"]
        WSAPI["API Gateway WebSocket<br/>$connect throttled,<br/>service integration, no Lambda"]
    end

    subgraph vpc["Own VPC — 3 AZs, per-service security groups, SG-to-SG only"]
        subgraph pub["Public subnets"]
            NAT["zonal NAT Gateway<br/>AZ a (session)"]
        end
        subgraph app["Private app subnets — /20, EKS-tagged"]
            VPCL["VPC Link v2 (session)"]
            ALB["internal ALB (session)<br/>admits the VPC link only"]
            subgraph ecs["ECS Fargate ARM64 (session) — base 1 on-demand + Spot, scheduled + target tracking"]
                WR["waiting-room"]
                SI["seat-inventory"]
                CP["checkout-payment"]
                TI["ticket-issuance"]
                NS["notification"]
                MIG["migration task<br/>one-off per deploy, RDS master"]
                REC["reconciliation task<br/>before every destroy, read-only"]
            end
        end
        subgraph iso["Isolated DB subnets — no route out"]
            REDIS[("Valkey · TLS (session)<br/>queue sorted sets")]
            PG[("RDS Postgres (session)<br/>checkout + ticketing dbs<br/>one DML-only role each")]
        end
        GWE["Gateway endpoints<br/>S3 + DynamoDB"]
    end

    subgraph regional["Regional services"]
        DDB[("DynamoDB<br/>seat-inventory · connections")]
        S3[("S3 QR bucket")]
        SQS(["SQS queues + DLQs"])
        SNS{{"SNS purchase-confirmed"}}
        SFN["Step Functions<br/>checkout saga (session)"]
        LAMBDA["3 Lambdas ARM64<br/>hold-cleanup · QR · admission notifier"]
        EB["EventBridge Scheduler<br/>hold cleanup (session)"]
        KMS["KMS CMK"]
        CW["CloudWatch alarms<br/>→ ops-alarms email"]
        AUD["CloudTrail · GuardDuty<br/>Access Analyzer"]
        SES["SES"]
    end

    Browser -->|"sign in"| COG
    Browser -->|"Bearer access token"| WAF --> APIGW
    Browser -->|"wss"| WSAPI -->|"$connect / $disconnect"| DDB
    APIGW -->|"private integration"| VPCL --> ALB -->|"JWT verified in each service"| WR & SI & CP & TI
    APIGW -->|"POST …/purchase<br/>StartExecution, no Lambda"| SFN
    SFN -->|"http:invoke via the stage,<br/>M2M token, same WAF"| APIGW
    SFN -->|"enqueue issuance · publish"| SQS & SNS
    SFN -.->|"NeedsHuman* → SagaNeedsHuman metric"| CW
    WR --> REDIS
    WR -->|"one message per admission"| SQS
    SI -->|"conditional writes"| GWE --> DDB
    CP & TI --> PG
    MIG -->|"create db + role, Flyway, grants"| PG
    REC -->|"SOLD = PAID = CAPTURED = tickets"| PG & DDB
    TI -->|"presign"| GWE --> S3
    SNS --> SQS --> TI & NS & LAMBDA
    LAMBDA -->|"QR render"| S3
    LAMBDA -->|"postToConnection"| WSAPI
    EB --> LAMBDA
    NS --> SES
    ecs -->|"SQS/SNS/Logs/ECR/Secrets/JWKS"| NAT
    KMS -.->|"encrypts"| PG & S3 & SQS & SFN
    AUD -.-> CW
```

**Why each store is where it is** — the split is the argument the project exists to make:

| Store | Holds | Chosen because |
|---|---|---|
| DynamoDB | seat state, holds | one item, extreme contention. A conditional write settles the race with no lock and no read-modify-write window |
| Valkey (Redis) sorted set | queue order | FIFO fairness needs a totally-ordered atomic ticket number, which `INCR` + `ZPOPMIN` give in one round trip |
| Postgres `checkout` | orders, payments | invariants that span rows and involve money — declared as constraints, not application checks |
| Postgres `ticketing` | tickets | separate bounded context, separate Flyway history, deliberately no FK to orders |
| S3 | QR images | large immutable blobs served by presigned URL, never proxied through a 0.25-vCPU task |
| Cognito user pool | identities, one scope | the only issuer. Every service verifies its JWTs itself, so nothing is trusted for *where* it came from — see §6 |

---

## 2. The purchase, end to end

One seat, happy path. Note where the boundaries are: the saga owns the orchestration,
each service owns exactly one store, and everything after the capture is asynchronous.
Every call from the client carries its access token, and every call from the saga carries
a machine-to-machine token; each service verifies the one it receives.

```mermaid
sequenceDiagram
    autonumber
    participant C as Client
    participant COG as Cognito
    participant E as API Gateway
    participant WR as waiting-room
    participant R as Redis
    participant SFN as Step Functions
    participant SI as seat-inventory
    participant D as DynamoDB
    participant CP as checkout-payment
    participant PG as Postgres
    participant GW as Payment gateway
    participant Q as SQS
    participant TI as ticket-issuance
    participant SNS as SNS topic
    participant NS as notification

    C->>COG: InitiateAuth
    COG-->>C: access token (sub, scope) + ID token (sub, email)

    C->>WR: POST /events/{e}/queue · Bearer access token
    Note over WR: verify JWT · token_use = access
    WR->>R: join.lua — HSETNX sub→token, INCR, ZADD
    R-->>WR: WAITING, position 42
    WR-->>C: token
    Note over C,WR: client polls GET /events/{e}/queue as itself — operator admits a batch with the ops scope
    WR->>R: admit.lua — ZPOPMIN n
    R-->>WR: admitted tokens + pass expiry

    C->>E: POST /events/{e}/purchase · ID token · {orderId, seatId, …}
    Note over E: Cognito authorizer verifies the ID token.<br/>customerRef ← claims.sub, email ← claims.email.<br/>Execution name = orderId
    E->>SFN: StartExecution
    E-->>C: 202 {orderId}
    Note over SFN: every http:invoke below carries a<br/>Bearer M2M token, scope ticketing/ops
    SFN->>WR: GET /events/{e}/admissions/{customerRef}
    WR->>R: position.lua — pass for this sub, unexpired?
    WR-->>SFN: admitted true · otherwise the execution fails NotAdmitted
    SFN->>SI: POST .../hold
    SI->>D: UpdateItem if AVAILABLE and priced · ReturnValues ALL_NEW
    D-->>SI: item, with priceCents
    SI-->>SFN: holdId, expiresAt, priceCents

    SFN->>CP: POST /orders  (orderId, customerRef, amountCents = the hold's price, idempotencyKey)
    CP->>PG: insert order PENDING — id is the client's orderId
    CP-->>SFN: orderId

    SFN->>CP: POST /orders/{id}/payment
    CP->>PG: tx 1 — insert payment PENDING
    CP->>GW: charge  (no transaction held)
    GW-->>CP: CAPTURED
    CP->>PG: tx 2 — payment CAPTURED + order PAID
    CP-->>SFN: paymentStatus CAPTURED

    SFN->>SI: POST .../purchase
    SI->>D: UpdateItem if HELD + holdId + not expired
    D-->>SI: SOLD

    SFN->>Q: sendMessage ticket-issuance-queue
    SFN->>SNS: publish purchase-confirmed (customerRef, email)
    C->>CP: GET /orders/{orderId} · Bearer access token
    CP-->>C: PAID — only if the order's customerRef is this sub

    Q-->>TI: TicketIssuanceMessage
    TI->>PG: insert ticket  (UNIQUE order_id, seat_id)
    TI->>Q: sendMessage qr-generation-queue (bare ticket id)
    SNS-->>NS: PurchaseConfirmedEvent
    NS->>NS: render + send email
```

---

## 3. The checkout saga

Straight from `checkout-saga.asl.json`. The shape worth reading is the **right-hand
side**: there are nine distinct failure states, because what compensation means changes
the instant money moves. Before anything is held there is nothing to undo (the admission
check); before the capture it is a hold release; after it, a refund followed by a release.

```mermaid
stateDiagram-v2
    [*] --> CheckAdmission

    CheckAdmission --> IsAdmitted: retry x2, then choice
    CheckAdmission --> AdmissionNotVerified: catch (fails closed)
    IsAdmitted --> HoldSeat: admitted = true
    IsAdmitted --> NotAdmitted: no unexpired pass

    HoldSeat --> CreateOrder: held, priced
    HoldSeat --> SeatUnavailable: catch

    CreateOrder --> ChargePayment: order created
    CreateOrder --> ReleaseSeat: catch

    ChargePayment --> PaymentCaptured: retry x3, then choice
    ChargePayment --> ReleaseSeat: catch

    PaymentCaptured --> ConfirmPurchase: paymentStatus = CAPTURED
    PaymentCaptured --> ReleaseSeat: declined

    ConfirmPurchase --> EnqueueTicketIssuance: seat SOLD (or already SOLD to this hold)
    ConfirmPurchase --> RefundPayment: 404, no retry
    ConfirmPurchase --> PaidButNotConfirmed: any other failure, after retries

    RefundPayment --> RefundSucceeded: retry x4, then choice
    RefundPayment --> RefundFailed: catch
    RefundSucceeded --> ReleaseSeatAfterRefund: refundStatus = SUCCEEDED
    RefundSucceeded --> RefundFailed: FAILED
    ReleaseSeatAfterRefund --> PurchaseRefunded: released, or 404 (best effort)

    EnqueueTicketIssuance --> NotifyPurchaseConfirmed: message on queue
    EnqueueTicketIssuance --> PaidButNotIssued: catch

    NotifyPurchaseConfirmed --> Succeeded
    Succeeded --> [*]

    ReleaseSeat --> PaymentFailed: hold released
    ReleaseSeat --> CompensationFailed: catch

    NotAdmitted --> [*]
    AdmissionNotVerified --> [*]
    SeatUnavailable --> [*]
    PaymentFailed --> [*]
    CompensationFailed --> [*]
    PaidButNotConfirmed --> [*]
    PaidButNotIssued --> [*]
    PurchaseRefunded --> [*]
    RefundFailed --> [*]
```

Three details that are easy to get wrong and are deliberate here:

- **A declined card is HTTP 200.** Compensation therefore hangs off the `PaymentCaptured`
  **Choice**, not off a `Catch`. `Catch` handles transport failures only — a `Catch`-based
  design would leave every decline running happily into ticket issuance.
- **After the capture, the compensation is a refund, and only on a definite answer.** A
  404 from `ConfirmPurchase` means the hold expired or was lost, and the seat is not this
  order's. That answer is trustworthy only because the confirm is idempotent: a retry
  whose predecessor committed gets 200, not 404 (§4). Before that change, a lost response
  turned a sold seat into a 404, and refunding on it would have handed out the seat for
  free. Only on a definite 404 does the saga refund the full capture and then release the
  hold. A timeout or 5xx after the retries still stops at `PaidButNotConfirmed`, because
  then nobody knows whether the seat sold. `PaidButNotIssued` stops too: the seat *is*
  sold, so the repair is a replay of the enqueue, never a refund.
- **`RefundFailed` is money still taken.** The order stays PAID beside a FAILED refund row,
  and the counter `checkout.refunds{outcome=failed}` is what makes it visible.
- **`CompensationFailed` is not a dead end in practice.** The hold's TTL and
  `hold-cleanup-lambda` are the backstop that returns the seat regardless.

---

## 4. Seat lifecycle

The one item every concurrency claim in this project is about. Every arrow is a single
DynamoDB `UpdateItem` guarded by a `ConditionExpression`, so concurrent attempts are
serialized by DynamoDB per item and exactly one wins.

```mermaid
stateDiagram-v2
    [*] --> AVAILABLE: seed<br/>attribute_not_exists(pk)

    AVAILABLE --> HELD: hold<br/>if status = AVAILABLE
    HELD --> AVAILABLE: release<br/>if HELD and holdId matches
    HELD --> AVAILABLE: cleanup lambda<br/>if HELD and holdId matches and expired
    HELD --> SOLD: purchase<br/>if HELD and holdId matches and NOT expired
    SOLD --> SOLD: purchase replayed<br/>condition fails, ALL_OLD shows<br/>SOLD under the same holdId → 200, no write

    SOLD --> [*]

    note right of HELD
        holdExpiresAt set — DynamoDB TTL armed
    end note
    note right of SOLD
        holdExpiresAt REMOVEd, so TTL
        can never delete a sold seat
    end note
```

---

## 5. Asynchronous edges

Everything downstream of the capture, plus the one edge that runs the other way — the
admission push, which starts at the waiting room rather than the saga. Every hop is
at-least-once, and each one names what makes redelivery harmless; the point being that not
one of them is a `findBy...`-then-write check.

```mermaid
flowchart TB
    SFN["Step Functions<br/>saga"]

    SFN -->|"sendMessage"| QI(["ticket-issuance-queue"])
    SFN -->|"publish"| T{{"purchase-confirmed topic"}}

    QI --> TI["ticket-issuance-service<br/>SqsMessagePump"]
    QI -.->|"maxReceiveCount"| DLQI(["issuance DLQ"])

    TI -->|"bare ticket id"| QQ(["qr-generation-queue"])
    QQ --> QRL["qr-generation-lambda"]
    QQ -.->|"maxReceiveCount"| DLQQ(["qr DLQ"])
    QRL --> S3[("S3")]

    T --> QN(["notifications-queue"])
    T -.->|"direct email subscription"| SESD["SES"]
    QN --> NS["notification-service"]
    QN -.->|"maxReceiveCount"| DLQN(["notifications DLQ"])
    NS --> SESD

    WR["waiting-room-service<br/>admit.lua ZPOPMIN"]
    WR -->|"one message per token"| QA(["queue-admissions"])
    QA --> WSN["queue-socket-lambda<br/>notifier"]
    QA -.->|"maxReceiveCount"| DLQA(["admissions DLQ"])
    WSN -->|"postToConnection"| WS["API Gateway WebSocket"]

    I1["idempotent: UNIQUE order_id, seat_id"] -.- TI
    I2["idempotent: deterministic S3 key<br/>+ pure renderer"] -.- QRL
    I3["NOT idempotent — a redelivery<br/>sends a second email (accepted)"] -.- NS
    I4["NOT idempotent — a redelivery<br/>sends a second ADMITTED frame (accepted);<br/>a closed socket 410s and is pruned"] -.- WSN
```

The asymmetry in that third note is the honest one: a duplicate ticket or a duplicate
charge is a defect, a duplicate confirmation email is an annoyance. The fix — a
`notifications_sent` table with a unique key — is deferred rather than faked with an
in-memory guard that would last exactly as long as one task.

The fourth is cheaper still, because an `ADMITTED` frame carries no state transition, only
news of one: a client that receives it twice learns the same thing twice. What makes the
whole edge safe to be best-effort is that it is not the only channel — the admission is
already durable in Redis, and `GET /events/{eventId}/queue` still reports it. The
socket removes the need to poll; it is not what makes the answer true. That is also why the
publish is deliberately *not* allowed to fail an admission: `ZPOPMIN` has already happened,
so a retry driven by a failed announcement would pop a second batch of people.

---

## 6. Identity and authorization

Every HTTP service verifies the caller's JWT itself — signature, issuer, expiry, and that
it is an *access* token — through the one filter chain `security-starter` installs. Nothing
is trusted because of where it came from. What a valid token may then do is decided by two
claims, and only two:

```mermaid
flowchart LR
    subgraph tokens["Who holds what"]
        CT["customer access token<br/>sub = the person<br/>scope = aws.cognito.signin.user.admin"]
        MT["machine-to-machine token<br/>sub = the client id<br/>scope = <b>ticketing/ops</b>"]
        IT["customer ID token<br/>sub + <b>email</b><br/>token_use = id"]
    end

    subgraph fan["Fan door — any valid access token, as its own sub"]
        F1["POST · GET /events/{id}/queue"]
        F2["GET /orders/{id} · POST …/cancel"]
        F3["GET /orders/{id}/tickets · GET /tickets/{id}/qr"]
    end

    subgraph ops["Ops door — scope ticketing/ops, or 403 at the filter"]
        O1["POST /admin/events/{id}/seats"]
        O2["POST /events/{id}/queue/admit"]
        O3["every seat-inventory endpoint<br/>hold · release · confirm"]
        O4["POST /orders · POST /orders/{id}/payment"]
    end

    P["POST /events/{id}/purchase<br/>API Gateway only — no service behind it"]

    CT --> fan
    MT --> ops
    MT --> fan
    IT --> P
    IT -.->|"401 — token_use ≠ access"| fan
    CT -.->|"403"| ops
```

Three consequences worth holding onto:

- **There is no admin role.** Seeding, admitting and the saga's own steps are opened by one
  scope that only the `ticket-ops` client can mint. A customer's token is valid, signed by
  the same pool, and refused before any handler runs — the refusal is the filter's, and
  every one of them is a test through the real chain.
- **"Not yours" is 404, never 403.** A 403 confirms the id is real, which is all anyone
  needs to walk the id space and learn who bought what. For the QR the check runs before
  the presigned URL is minted: the point is the credential, not the status code.
- **The customer cannot lie about who is buying.** `customerRef` and `email` enter the
  saga from the ID token's verified claims at API Gateway; the body may carry them and
  they are not read. From there every row — order, ticket, confirmation — carries a value
  the customer never typed.

**One place per person** belongs here too, because it is an authorization property with a
concurrency proof: `join.lua` claims the customer's token with `HSETNX` in the same round
trip that enqueues it. Two hundred concurrent joins from one `sub` yield one place. Without
it the queue's FIFO guarantee is about tokens, not people.

**The trust boundary, stated.** Phase 2 made it structural: the ALB is internal, its security
group admits only the VPC link's, and `X-Edge-Secret` is gone ([ADR 0003](adr/0003-private-alb-behind-rest.md)).
No request reaches a service without crossing the stage, and therefore WAF; the services still
verify every JWT themselves, so identity never depends on where a request came from.

---

## 7. Telemetry

Built and run on AWS in slice 7 (`runbook-observability.md`). Every Fargate service exports traces and
metrics over OTLP to a collector on its own task's loopback — the ADOT collector as a
sidecar — which forwards to X-Ray and CloudWatch. Nothing in a service knows the backend.
The `X-Amzn-Trace-Id` header API Gateway and the ALB stamp on a request is joined, the
AWS SDK interceptor writes the trace into every SQS message, and the consumers open their
span under it, so a purchase is one trace from the edge through the saga, the queue and
the issuance insert. The meters, and why each one, are in
[`observability-starter/ARCHITECTURE.md`](../observability-starter/ARCHITECTURE.md).

On AWS (2026-09-15) one purchase was one trace of 18 segments: the `ticket-edge` stage, the
saga's four `http:invoke` calls back through it, the `DynamoDB UpdateItem` subsegments, and
both SQS consumer spans. Two gaps remain, both listed in `phase1-retro.md` §7. Step
Functions emits no segment of its own, although the header passes through it. The QR
Lambda shows up as a separate linked trace, which is how Lambda handles SQS triggers. The
metrics feed the `ticket-waiting-room` dashboard, whose source is
`docs/dashboard-ticket-waiting-room.json`.

```mermaid
flowchart LR
    APIGW["API Gateway<br/>X-Amzn-Trace-Id"] --> SVC
    subgraph task["Fargate task"]
        SVC["service"] -->|"OTLP :4318"| ADOT["ADOT collector<br/>sidecar"]
    end
    SVC -->|"AWSTraceHeader on SendMessage"| Q[("SQS")] --> CONS["consumer<br/>span under the producer's trace"]
    ADOT --> XR["X-Ray"]
    ADOT --> CW["CloudWatch<br/>metrics via EMF"] --> DB["dashboard<br/>ticket-waiting-room"]
```

## 8. Build status by slice

```mermaid
flowchart LR
    S0["0 · account<br/>foundations"] --> S1["1 · seat inventory<br/>DynamoDB + Fargate"]
    S1 --> S2["2 · hold expiration<br/>EventBridge + Lambda"]
    S2 --> S3["3 · waiting room<br/>ElastiCache Redis"]
    S3 --> S4["4 · checkout saga<br/>Step Functions + RDS + SQS"]
    S4 --> S5["5 · issuance + notification<br/>SQS, S3, SNS, SES"]
    S5 --> S6["6 · edge & auth<br/>ALB + APIGW + WebSocket<br/>Cognito + WAF"]
    S6 --> S7["7 · observability + proof<br/>ADOT, X-Ray, dashboard<br/>load test: 0 double-sold"]
    S7 --> S8["8 · wrap-up<br/>README, sweep, retro"]
    S8 --> P2["Phase 2 · Terraform<br/>two stacks, CI/CD by OIDC,<br/>proof re-run: 0 double-sold"]
    P2 --> P3["Phase 3 · EKS<br/>+ socket tickets, gate check-in,<br/>server-side p99, AOT cache"]

    classDef done fill:#2f6f4f,stroke:#1d4632,color:#fff;
    classDef todo stroke-dasharray:5 4;
    class S0,S1,S2,S3,S4,S5,S6,S7,S8,P2 done;
    class P3 todo;
```
