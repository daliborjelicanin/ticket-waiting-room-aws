# Phase 2 Retro — Input for EKS (Phase 3)

Phase 2 rebuilt the Phase 1 system as Terraform: two root stacks, 24 modules, CI/CD through
GitHub Actions with OIDC, and the concurrency proof re-run on the rebuilt stack. This document
is the cross-cutting layer Phase 3 needs before re-platforming onto EKS. The per-decision detail
stays in `phase2-plan.md` (D1–D27, and each slice's dated findings), and the eight decisions
that are expensive to reverse are ADRs in `adr/`. This retro points to them rather than
repeating them.

Written 2026-12-03, the morning after the slice 5 proof session. Its `session.sh down`
destroyed 75 resources and the account sweep reported nothing billing by the hour.

## What Phase 2 Settled — Carry Over Unchanged

- **The proof holds on the rebuilt stack.** At the proof size (0.5 vCPU / 1 GB, `FARGATE` base 1
  plus Spot), 200 VUs racing 10 seats gave 10 won / 190 lost / 0 unexpected at one task and at
  two. In the purchase race, 50 admitted buyers produced 10 sales. The reconciliation task gave
  **SOLD 10 = PAID 10 = CAPTURED 10 = tickets 10, 0 double-sold**.
- **Two stacks** ([ADR 0002](adr/0002-two-stacks.md)): foundation stands, and session is created
  from nothing for each proof and destroyed after it. A full session is up in about 18 minutes
  and down in about 15.
- **Own modules wherever defaults are the design** ([ADR 0001](adr/0001-hybrid-modules.md)). Each
  of the Phase 1 retro's pinned defaults is asserted by a plan-only module test, and each guard
  has been proven by breaking its line.
- **The backend is reachable only through the stage** ([ADR 0003](adr/0003-private-alb-behind-rest.md)):
  internal ALB behind a VPC Link v2, `X-Edge-Secret` deleted.
- **Postgres enforces the bounded contexts** ([ADR 0004](adr/0004-database-role-per-service.md)):
  one DML-only role per service, migrations as a one-off task before the deploy, a read-only
  role for the reconciliation.
- **CI cannot escalate unattended** ([ADR 0005](adr/0005-four-ci-roles.md)): four roles, and IAM
  writes only through the reviewed foundation apply. Foundation is applied from CI only.
- **One script owns the deploy order** ([ADR 0006](adr/0006-terraform-deploys-services.md)):
  `session.sh up|down`, wrapped by `session.yml` and the hourly reaper.
- **Every alarm is proven by its email, not its state** (D16). ALARM and OK arrived for a DLQ
  message and for a stopped consumer, and the saga-needs-human alarm fired on a RefundFailed
  purchase.

## 1. What Changed Between Phase 1 And Phase 2, In Numbers

| | Phase 1 (hand-built) | Phase 2 (Terraform) |
|---|---|---|
| Rebuild from nothing | days of runbook steps | `session.sh up`, about 18 min, no hand-typed value |
| Losers' p99, seat race, one task | 5.0 s | 3.84 s (proof size) |
| Losers' p99, two tasks in two AZs | not run | **1.37 s** |
| Edge protection | public ALB + secret header | internal ALB, WAF in the only path |
| Database identity | both services as the RDS master | one DML-only role each; `CONNECT` revoked from `PUBLIC` |
| Deploy credentials | the owner's SSO session | OIDC, four roles, approval before IAM |
| Alarm proof | in ALARM state | email received, ALARM and OK |
| Invariant check | `invariants.sh` from the laptop | a one-off ECS task before every destroy |

**What the second task taught** (slice 5's *Learn* line): a lost race costs as much as a won
one. The conditional write fails at DynamoDB in milliseconds, but the request has already queued
for a thread on one 0.5 vCPU task. A second task in a second AZ cut the losers' p99 2.8×, and
the winners' too (892 to 575 ms). The lock was never the slow part. Capacity was, and the
waiting room's admission rate is what bounds it.

## 2. Where The Account Disagreed With The Plan

Each is dated in the plan where it was found. They are collected here because the pattern
matters more than any one of them: **the documented shape was wrong, and only the real event,
log or error showed it.**

- **WAF on a REST stage computes no JA4** (slice 2). The fleet-fingerprint rule was removed; a
  JA4 rule needs CloudFront or an ALB-attached ACL.
- **EventBridge gets `"error": null` for a CMK-encrypted state machine** (slice 5). An alarm rule
  matching the saga's error name never fired, even though AWS's own pattern test matched the
  documented event. The saga now publishes `SagaNeedsHuman` itself, from a `NeedsHuman*` Task
  in front of each Fail state that needs a human.
- **Alarms on a metric that does not exist fire** (slice 5). The "tasks short" alarms read
  Container Insights, which is off by design (D7), and three more fired at creation on the
  minutes before their metric existed. Session alarms are now created disarmed and armed by
  `session.sh` once they are all OK.
- **`awsemf`'s `detailed_metrics` gives no percentiles for histograms** (slice 5). The p99
  widgets read 0, because the timers still leave as statistic sets. Carried into Phase 3.
- **`GetFunction` decrypts with the caller's key permissions** (slice 4). `tf-plan`'s blanket
  `kms:Decrypt` deny showed every Lambda as changed; it now excepts `kms:ViaService = lambda`.
- **GitHub issues the immutable OIDC subject** (`<owner>@<id>/<repo>@<id>`), not the documented
  short form (slice 0). The trust policies match it.
- **A re-run of `session.sh up` destroyed the running services** until its last stage (slice 4).
  Stage 1 now holds them on their running digests.
- **`terraform destroy` plans the current config first** (slice 5): with the defaults, the
  provider refused a capacity change, so a session applied with `capacity=FARGATE` could be
  neither destroyed nor reaped. `down` now destroys with `-refresh=false`. This is untested on a
  live session; the next `down` is its test.
- **A fresh 120 MB Lambda image hit the 10 s INIT limit** on its first cold start (slice 1).
  Lambda re-ran init inside the invoke, and the message still succeeded.
- **The JDK AOT cache needs three flags to load at all** (slice 5): Serial GC pinned, training
  with the task's memory, and AOT class linking off. With linking on, Temurin 26.0.2 fails with
  an `InternalError`.
- **An AWS NAT address is not on the anonymous-IP list** (slice 5). A probe from a Fargate task
  was evaluated by the rule and not matched. The positive proof needs a listed address.
- **A real DLQ message sat in ALARM for eleven days** (found at slice 5): an SES-sandbox bounce
  from 2026-11-19. The alarm was right; nobody had read it. Alarms prove themselves only if an
  ALARM email is acted on.

## 3. Carried Into Phase 3 As Open Work

| Item | Why it moved | What Phase 3 does |
|---|---|---|
| Slice 6: WebSocket connect tickets (D18, [ADR 0007](adr/0007-websocket-connect-tickets.md)) | session-sized functional work, not Terraform | the `TransactWriteItems` spike through `$connect`, the ticket endpoint, the race test |
| Slice 6: gate verification and atomic check-in (D19) | same | endpoint, `ticketing/gate` scope, race test |
| Slice 6: Step Functions X-Ray segment (Phase 1 retro §7) | same | trace the saga end to end in one segment |
| Server-side p99 | `detailed_metrics` was not enough | Micrometer base-2 exponential histograms over OTLP, verified on a session |
| AOT cache on Fargate (D7) | needs a native arm64 build | build `Dockerfile.aot` on `images.yml`'s arm64 runner; compare with the recorded baseline (seat-inventory 10.7–20.6 s, checkout 22.4–37.3 s) |
| anonymous-IP positive block | no listed address at hand | one request from a listed address, read in `waf-logs.sh` |
| `-refresh=false` destroy | found and fixed after the last session | confirmed by the next `session.sh down` |
| GuardDuty cost after the trial | the trial ends mid-month | read the usage estimate on 2026-12-14 (D27) |

## 4. Seams For EKS — What Is Ready

[ADR 0008](adr/0008-phase-3-seams.md) and `infra/live/eks/README.md` hold the detail. In short:

- `modules/ecs-service` owns only the task definition, the service and autoscaling. Phase 3
  replaces it and nothing else in `live/session`.
- `modules/iam` takes the task roles' trust as an input: `workload_platform = "eks"` switches
  them to Pod Identity scoped to each service's own service account, with the same permission
  policy. Sessions are ephemeral, so the switch costs nothing between sessions.
- The ALB and its target groups stay Terraform's; `TargetGroupBinding` registers pods into them.
- The app subnets are `/20` and tagged for internal load balancers.
- Configuration is environment variables only, so External Secrets Operator writes the same names.
- Decisions left for Phase 3: Security Groups for Pods or network policies; Helm or Argo CD for
  the workloads; Argo Rollouts in place of CodeDeploy; whether ECS and EKS ever run side by side
  (both principals in the trust).

## 5. Process Lessons

- **Prove the real event, not the documented one.** Three of the findings above passed every
  test written against AWS's documented shape. The fix each time was a temporary capture of the
  real thing (an EventBridge rule into a queue, a raw EMF record, a WAF log line), then deleting
  the capture.
- **A test is trusted after it has failed.** Every module guard was broken once to watch it
  fail, so an assertion that could never fail does not survive into CI.
- **Foundation from CI only** was the right line to draw at slice 4. After that, every foundation
  change went through a plan comment and an approval, and there were no surprises at apply.
- **Short sessions, always reaped.** `expires_at` plus the hourly reaper meant a forgotten session
  could not run up the bill. GitHub's cron ran late on 2026-12-02 (no reaper run for five hours),
  which is worth knowing: the reaper is a backstop, not a timer.
- **Identifiers stay out of logs and git by construction.** Masking in every CI job, plan
  summaries instead of plans, and run-time lookups in scripts kept the public repository clean.
  The one leak path left is a person's terminal: a raw AWS error or log dump prints the account
  id, so mask before printing, not after.
