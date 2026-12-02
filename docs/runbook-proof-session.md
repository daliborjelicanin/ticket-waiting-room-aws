# Runbook: the slice 5 proof session (Phase 2)

One session that proves what slice 5 asks: alarms reach the inbox, every buyer rule blocks
under its own name, the concurrency proof at the proof task size, the AOT start-up spike, and
the reconciliation as the verdict before the destroy. Roughly two hours at **≈ $0.30/h**.
Record the numbers in `docs/phase2-plan.md` (slice 5), never an identifier (CLAUDE.md).

## 0. Before: the push and the foundation apply

The slice 5 code lands in one push to `main`. Three workflows start; the order matters:

1. **`images.yml`** rebuilds every image (`settings.gradle.kts` changed). The new
   `reconciliation-task` job **fails** on its push: its ECR repository does not exist until
   step 2. Expected.
2. **`terraform.yml`** waits for the `foundation` reviewer. **Approve it after `images.yml` has
   finished**, so its plan picks up the three new Lambda digests too. Expect 13 to add, 4 to
   change (+3 Lambda image updates), 0 to destroy:
   - **added:** the reconciliation repository, log group and two roles, the saga alert's rule and
     target, 4 SSM parameters;
   - **changed:** the migration role (it now reads the reconcile secret), the collector config
     (`detailed_metrics`), the dashboard, the `service-errors` query.
3. **Re-run the failed `reconciliation-task` job** in that `images.yml` run (*Re-run failed
   jobs*). Its digest lands in SSM `/twr/dev/images/reconciliation-task`.

Then, on the owner's machine:

```bash
aws sso login --profile twr-dev
source infra/scripts/tf-env.sh          # on its own; re-sourced after the images, for the digests
```

## 1. Up, at the proof size

Locally, not through `session.yml`: the load-test allow-list address must never be a workflow
input (D6, D14).

```bash
MYIP=$(curl -s https://checkip.amazonaws.com)/32    # never written anywhere
START=$(date -u -d '+35 min' +%Y-%m-%dT%H:%M:00)     # when the load test will start
AUTO_APPROVE=1 SESSION_HOURS=3 infra/scripts/session.sh up -- \
  -var capacity=FARGATE -var desired_count=1 \
  -var 'task_size={"seat-inventory":"proof","checkout":"proof","waiting-room":"proof"}' \
  -var "loadtest_allow_cidr=$MYIP" \
  -var "scheduled_scaling={\"seat-inventory\":{\"onsale\":{\"schedule\":\"at($START)\",\"min_capacity\":2,\"max_capacity\":4}},\"checkout\":{\"onsale\":{\"schedule\":\"at($START)\",\"min_capacity\":2,\"max_capacity\":4}}}"
```

`FARGATE` is the D7 mix: one on-demand task as the base, Spot above it. The ALB's health check
is the readiness group (`/actuator/health/readiness`), so a new task takes traffic only once
ready. **Record:** the time `session.sh up` took, and the smoke lines.

## 2. Alarms delivered to the inbox (D16)

```bash
infra/scripts/alarm-drill.sh dlq         # ALARM, purge, OK: two emails
infra/scripts/alarm-drill.sh consumer    # issuance to 0, the queue ages, ALARM, restored, OK
infra/scripts/alarm-drill.sh saga        # prints the RefundFailed recipe; run it, check the email
```

**Pass:** for each, the ALARM *and* the OK email arrive (for the saga, one "Saga needs a
human: RefundFailed" email; a `tok_decline` purchase must send none). An alarm that reaches
ALARM with no email is the D11 key-policy failure. **Record:** minutes from symptom to email.

## 3. The WAF proof (D6)

From the owner's machine, which is allow-listed: drop the allow-list first, or the proof
proves nothing. Re-apply without `loadtest_allow_cidr` (it is a one-rule change), run the
proof, then put it back for §4.

```bash
AUTO_APPROVE=1 infra/scripts/session.sh up -- -var capacity=FARGATE -var 'task_size={"seat-inventory":"proof","checkout":"proof","waiting-room":"proof"}'
load-test/scripts/waf-proof.sh           # bot, credential, flood
# about 5 minutes later (WAF's S3 delivery):
load-test/scripts/waf-logs.sh <the start time it printed>
```

**anonymous-ip:** in AWS CloudShell (an AWS address, which the list labels as a hosting
provider), send one buyer-entry request with a browser User-Agent to the invoke URL
(`terraform -chdir=infra/live/session output -raw invoke_url`, copied by hand, not saved), then
read `waf-logs.sh` for `AWSManagedRulesAnonymousIpList`.
*2026-12-02:* a Fargate task sending out through the session NAT is **not** a substitute: the
NAT's address is not on the list, so the rule is evaluated and does not match. Use an address
that is (CloudShell's, a VPN or Tor exit), or record the rule as evaluated only.

**Pass:** BLOCKs under `bot-control/…`, `credential-guard`, `flood-guard` and
`anonymous-ip/…`, each on `POST /events/{id}/queue`, and no buyer rule on any other path.

## 4. The concurrency proof

Re-apply with the allow-list and the scale-up as in §1, then from `load-test/README.md`:

```bash
load-test/scripts/mint-tokens.sh 0
k6 run -e API=$API -e EVENT=race-$(date +%s) -e VUS=200 -e SEATS=10 k6/seat-race.js
load-test/scripts/mint-tokens.sh 50
k6 run -e API=$API -e EVENT=buy-$(date +%s) -e USERS=50 -e SEATS=10 k6/purchase-race.js
```

**Watch** (dashboard `twr-dev`): the scheduled action raising seat-inventory and checkout to 2
at `$START`, then target tracking (`ALBRequestCountPerTarget`) moving them, the server-side p99
per endpoint (new with `detailed_metrics`), and the charge and refund outcomes.
**Record:** k6's p99 for winners and losers, tasks per service over the run, and what the
second task and the second AZ did to the losers' p99 (the slice's *Learn* line).

## 5. The AOT start-up spike (D7)

Build and push the AOT image for seat-inventory by hand (the owner's admin role; the tag is new,
so the immutable repository accepts it), then run seat-inventory on it at 0.5 vCPU:

```bash
./gradlew :seat-inventory-service:bootJar
REG=$(aws sts get-caller-identity --query Account --output text).dkr.ecr.eu-central-1.amazonaws.com
aws ecr get-login-password | docker login --username AWS --password-stdin "$REG" >/dev/null
docker buildx build --platform linux/arm64 --provenance=false --sbom=false --push \
  -f seat-inventory-service/Dockerfile.aot -t "$REG/twr-dev-seat-inventory-service:$(git rev-parse --short HEAD)-aot" \
  --metadata-file /tmp/aot.json seat-inventory-service
AOT=$(jq -r '."containerimage.digest"' /tmp/aot.json); docker logout "$REG" >/dev/null
SPIKE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
TF_VAR_image_digests=$(OVERRIDES="{\"seat-inventory-service\":\"$AOT\"}" infra/scripts/image-digests.sh) \
  AUTO_APPROVE=1 infra/scripts/session.sh up -- -var 'task_size={"seat-inventory":"proof"}'
TF_VAR_image_digests=$(infra/scripts/image-digests.sh) \
  AUTO_APPROVE=1 infra/scripts/session.sh up -- -var 'task_size={"seat-inventory":"proof"}'
infra/scripts/startup-times.sh seat-inventory "$SPIKE"
```

**Record** both images' start times in `docs/spike-aot-cache.md` and decide there.

## 6. Down: the reconciliation is the verdict

```bash
AUTO_APPROVE=1 infra/scripts/session.sh down
```

`down` runs `reconcile.sh` first: one line per event of the session, then
`RESULT: 0 double-sold seats` (exit 0) or `INVARIANT VIOLATED` (exit 1). The destroy runs
either way; a violation still fails the command after it. **Record** the RESULT line and the
per-event counts (SOLD = PAID = CAPTURED = tickets) as slice 5's verify line. The sweep must
end `nothing billing by the hour`.
