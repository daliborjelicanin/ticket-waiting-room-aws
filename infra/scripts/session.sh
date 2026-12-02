#!/usr/bin/env bash
# The session stack, brought up in the order D23 requires and down again: one script, run by
# the owner now and wrapped by session.yml from slice 4, so the order lives in one place.
#
#   source infra/scripts/tf-env.sh
#   infra/scripts/session.sh up                     # everything, in stages
#   infra/scripts/session.sh up -- -var task_size='{"seat-inventory":"proof"}'
#   infra/scripts/session.sh down                   # destroy, then the account sweep
#
# up:
#   0. write SSM /twr/<env>/session/expires_at = now + SESSION_HOURS (default 4): the hourly
#      session-reaper destroys the session after it (D15). Written first, so a half-built
#      session is reaped too. Running `up` again extends it; that is how a session lives longer.
#   1. apply data, edge, saga and seat-inventory (it waits for steady state). seat-inventory
#      goes first because the refund path needs its idempotent confirm before the saga runs.
#      On a session that is already up (a rollback, an extension), the services already
#      running are kept in this stage, each held on the digest it runs now: left out, they
#      would be destroyed until stage 3 (found 2026-12-01), and rolled ahead, they would meet
#      a schema their migration has not created yet.
#   2. migrate.sh checkout, then ticketing: the databases and roles exist before their
#      services start, and a failed migration stops here, before any service sees the schema.
#   3. apply every service.
#   4. smoke.sh: every service running, each HTTP route answering 401 through the edge.
#   5. arm the session alarms: they are created with their actions off (a new alarm fires on
#      the minutes before its metric existed); once every one has settled to OK, or after 8
#      minutes, their actions are enabled, so from here on only a real change emails anyone.
# down: reconcile.sh (the invariant across the three stores, D16), destroy, delete expires_at,
#   run the account sweep. The destroy happens whatever the reconciliation says; a violated
#   invariant (or one that could not be checked) still fails the run, after the destroy.
# Each apply asks for approval; AUTO_APPROVE=1 skips that (session.yml, the reaper).
#
# In GitHub Actions (session.yml, session-reaper.yml) the role's credentials stand in for the
# profile, and Terraform runs with -json through tf-log.sh: a public log gets addresses and
# actions, never attribute values (D14).
# Arguments after `--` go to every apply (and the destroy), e.g. a -var for the load test.
#
# Needs the five service images' digests in TF_VAR_image_digests (tf-env.sh reads them from
# SSM /twr/<env>/images, written when an image is pushed).
set -euo pipefail
CMD=${1:?up or down}
shift
[[ "${1:-}" == "--" ]] && shift
EXTRA=("$@")
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT="$HERE/../live/session"
CI=${GITHUB_ACTIONS:-false}
if [[ "$CI" == true ]]; then
  : "${TF_VAR_account_id:?the account id, from the AWS_ACCOUNT_ID secret}"
  [[ "${AUTO_APPROVE:-}" == 1 ]] || { echo "in CI, AUTO_APPROVE=1 (nobody can answer the prompt)" >&2; exit 2; }
else
  [[ "${AWS_PROFILE:-}" == twr-dev ]] || { echo "AWS_PROFILE is not twr-dev -- source infra/scripts/tf-env.sh first" >&2; exit 2; }
fi
EXPIRES_PARAM="/twr/${TF_VAR_env:-dev}/session/expires_at"

ALL_SERVICES='["seat-inventory","waiting-room","checkout","issuance","notification"]'
# Everything the services need. WAF included: the saga's own requests pass it (D5), and its
# baseline is reviewed against them before it blocks (D6).
TOGGLES=(-var enable_nat=true -var enable_alb=true -var enable_waf=true
         -var enable_db=true -var enable_cache=true -var enable_saga=true)

approve=()
[[ "${AUTO_APPROVE:-}" == 1 ]] && approve=(-auto-approve)

stage() { echo; echo "=== session.sh: $*"; }

# apply|destroy, with the toggles, the given services and any further -var. In CI: -json
# through tf-log.sh.
tf() {
  local cmd=$1 services=$2
  shift 2
  if [[ "$CI" == true ]]; then
    terraform -chdir="$ROOT" "$cmd" -input=false -lock-timeout=5m -auto-approve -json \
      "${TOGGLES[@]}" -var "services=$services" "$@" "${EXTRA[@]}" | "$HERE/tf-log.sh"
    return "${PIPESTATUS[0]}"
  fi
  terraform -chdir="$ROOT" "$cmd" -input=false "${approve[@]}" "${TOGGLES[@]}" -var "services=$services" "$@" "${EXTRA[@]}"
}
apply() { tf apply "$@"; }

# Step 5: wait for the session alarms (modules/session-alarms) to settle, then enable their
# actions. One not OK after 8 minutes is armed anyway and named: it is either real or will
# email its recovery, and an alarm left disarmed would hide the next real failure.
arm_alarms() {
  local p="twr-${TF_VAR_env:-dev}" end=$((SECONDS + 480)) names pending
  names=$(aws cloudwatch describe-alarms --alarm-name-prefix "$p-" --query 'MetricAlarms[].AlarmName' --output text |
    tr '\t' '\n' | grep -E "^$p-(alb-target-5xx|unhealthy-|no-task-)" || true)
  [[ -n "$names" ]] || { echo "no session alarms to arm"; return 0; }
  while :; do
    # shellcheck disable=SC2086,SC2016  # one word per alarm name; the backticks are JMESPath
    pending=$(aws cloudwatch describe-alarms --alarm-names $names --query 'MetricAlarms[?StateValue!=`OK`].AlarmName' --output text)
    [[ -z "$pending" || "$pending" == None ]] && break
    ((SECONDS < end)) || { echo "not OK after 8 minutes, armed anyway: $pending"; break; }
    sleep 20
  done
  # shellcheck disable=SC2086
  aws cloudwatch enable-alarm-actions --alarm-names $names
  echo "armed $(wc -w <<<"$names") session alarms"
}

# The services this session runs now, from the state (none on a cold start).
running_services() {
  terraform -chdir="$ROOT" state list 2>/dev/null |
    sed -n 's/^module\.service\["\([a-z-]*\)"\]\.aws_ecs_service\.this$/\1/p'
}

# The digest a running service's task runs (its own container, not the collector sidecar).
running_digest() {
  local td
  td=$(aws ecs describe-services --cluster "twr-${TF_VAR_env:-dev}" --services "twr-${TF_VAR_env:-dev}-$1" \
    --query 'services[0].taskDefinition' --output text)
  aws ecs describe-task-definition --task-definition "$td" \
    --query "taskDefinition.containerDefinitions[?name=='$1'].image | [0]" --output text |
    grep -o 'sha256:[0-9a-f]\{64\}'
}

case "$CMD" in
  up)
    missing=$(python3 -c '
import json, os, sys
have = json.loads(os.environ.get("TF_VAR_image_digests") or "{}")
need = ["seat-inventory-service", "waiting-room-service", "checkout-payment-service",
        "ticket-issuance-service", "notification-service"]
print(" ".join(r for r in need if r not in have))')
    [[ -z "$missing" ]] || { echo "no image digest for: $missing (push it, then re-source tf-env.sh)" >&2; exit 2; }

    hours=${SESSION_HOURS:-4}
    if ! [[ "$hours" =~ ^[0-9]+$ ]] || ((hours < 1 || hours > 24)); then
      echo "SESSION_HOURS is 1..24, not '$hours'" >&2; exit 2
    fi
    expires=$(date -u -d "+$hours hours" +%Y-%m-%dT%H:%M:%SZ)
    aws ssm put-parameter --name "$EXPIRES_PARAM" --type String --overwrite --value "$expires" >/dev/null
    stage "expires_at $expires (the reaper destroys the session after it; run up again to extend)"

    stage "1/3 data, edge, saga, seat-inventory"
    first='["seat-inventory"]' held='{}'
    mapfile -t running < <(running_services)
    if ((${#running[@]})); then
      held=$(for svc in "${running[@]}"; do
        [[ "$svc" == seat-inventory ]] && continue
        printf '%s %s\n' "$svc" "$(running_digest "$svc")"
      done | jq -R -s -c 'split("\n") | map(select(length > 0) | split(" ") | select(length == 2 and .[1] != "") | {(.[0]): .[1]}) | add // {}')
      first=$(printf '%s\n' seat-inventory "${running[@]}" | sort -u | jq -R -s -c 'split("\n") | map(select(length > 0))')
      echo "already up: ${running[*]}; held on their running images until the migrations: $(jq -r 'keys | join(", ")' <<<"$held")"
    fi
    apply "$first" -var "service_image_overrides=$held"

    stage "2/3 migrations"
    "$HERE/migrate.sh" checkout
    "$HERE/migrate.sh" ticketing

    stage "3/3 every service"
    apply "$ALL_SERVICES"

    stage "smoke"
    "$HERE/smoke.sh"

    stage "arm the session alarms"
    arm_alarms

    stage "up until $expires"
    [[ "$CI" == true ]] || echo "edge: terraform -chdir=infra/live/session output -raw invoke_url"
    ;;
  down)
    reconciled=0
    if aws ecs describe-task-definition --task-definition "twr-${TF_VAR_env:-dev}-reconcile" >/dev/null 2>&1; then
      stage "reconcile"
      "$HERE/reconcile.sh" || reconciled=$?
    else
      stage "reconcile: skipped (no reconcile task definition: no database, or the image not pushed)"
    fi

    stage "destroy"
    # -refresh=false: destroy otherwise plans the current config first, with the defaults, and
    # the provider refuses a capacity change on that plan ("force_new_deployment should be
    # true"), so a session applied with capacity=FARGATE could not be destroyed, or reaped,
    # without repeating its -vars (found 2026-12-02). The state is enough to delete from.
    tf destroy "$ALL_SERVICES" -refresh=false
    aws ssm delete-parameter --name "$EXPIRES_PARAM" 2>/dev/null || true
    stage "sweep"
    swept=0
    if [[ "$CI" == true ]]; then
      "$HERE/../../scripts/teardown-sweep.sh" 2>&1 | "$HERE/mask-ids.sh" || swept=$?
    else
      "$HERE/../../scripts/teardown-sweep.sh" || swept=$?
    fi
    if ((reconciled != 0)); then
      stage "down, but the reconciliation FAILED (exit $reconciled): read its report above"
      exit "$reconciled"
    fi
    exit "$swept"
    ;;
  *)
    echo "usage: session.sh up|down [-- <terraform args>]" >&2
    exit 2
    ;;
esac
