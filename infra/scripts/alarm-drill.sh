#!/usr/bin/env bash
# Slice 5's alarm proof (D16): force each symptom, wait for its alarm, put things back. The
# proof is the email in the owner's inbox (the ops-alarms subscription), ALARM and then OK;
# this script only makes the symptom and watches the alarm state.
#
#   infra/scripts/alarm-drill.sh dlq        # a message on the ticket-issuance DLQ   (foundation alarm)
#   infra/scripts/alarm-drill.sh consumer   # issuance stopped, its queue ageing     (foundation alarm)
#   infra/scripts/alarm-drill.sh saga       # how to force RefundFailed               (foundation alarm)
#
# After `source infra/scripts/tf-env.sh`, as the owner (it sends to a queue and scales a
# service, which the CI roles cannot). `consumer` needs the session up. Each mode restores what
# it changed, even when interrupted. Prints alarm names and states, never an ARN or a URL.
set -euo pipefail
MODE=${1:?dlq, consumer or saga}
[[ "${AWS_PROFILE:-}" == twr-dev ]] || { echo "AWS_PROFILE is not twr-dev -- source infra/scripts/tf-env.sh first" >&2; exit 2; }
P=twr-${TF_VAR_env:-dev}

# Polls an alarm until it reaches the state, up to the given minutes (SQS publishes its
# metrics every minute, a few minutes late).
wait_state() { # alarm, state, minutes
  local end=$((SECONDS + $3 * 60)) state
  while ((SECONDS < end)); do
    state=$(aws cloudwatch describe-alarms --alarm-names "$1" --query 'MetricAlarms[0].StateValue' --output text)
    if [[ "$state" == "$2" ]]; then echo "  $1: $state after $((SECONDS / 60)) min"; return 0; fi
    sleep 20
  done
  echo "  $1: still $state after $3 min" >&2; return 1
}

case "$MODE" in
  dlq)
    q=$(aws sqs get-queue-url --queue-name "$P-ticket-issuance-dlq" --query QueueUrl --output text)
    trap 'aws sqs purge-queue --queue-url "$q" && echo "  purged the DLQ"' EXIT
    aws sqs send-message --queue-url "$q" --message-body '{"drill":"alarm-drill.sh dlq"}' >/dev/null
    echo "dlq: one message on $P-ticket-issuance-dlq; waiting for the alarm (and the email)"
    wait_state "$P-dlq-ticket-issuance" ALARM 10
    aws sqs purge-queue --queue-url "$q"; trap - EXIT
    echo "  purged; waiting for OK (and its email)"
    wait_state "$P-dlq-ticket-issuance" OK 15
    ;;
  consumer)
    svc="$P-issuance"
    q=$(aws sqs get-queue-url --queue-name "$P-ticket-issuance" --query QueueUrl --output text)
    restore() {
      aws sqs purge-queue --queue-url "$q" 2>/dev/null && echo "  purged the drill message"
      aws ecs update-service --cluster "$P" --service "$svc" --desired-count 1 >/dev/null && echo "  issuance back to 1 task"
    }
    trap restore EXIT
    aws ecs update-service --cluster "$P" --service "$svc" --desired-count 0 >/dev/null
    aws ecs wait services-stable --cluster "$P" --services "$svc"
    # Never consumed: purged before issuance starts again, so its shape does not matter.
    aws sqs send-message --queue-url "$q" --message-body '{"drill":"alarm-drill.sh consumer"}' >/dev/null
    echo "consumer: issuance at 0 tasks, one message waiting; the age alarm fires at 3x the visibility timeout"
    wait_state "$P-queue-age-ticket-issuance" ALARM 15
    restore; trap - EXIT
    wait_state "$P-queue-age-ticket-issuance" OK 15
    ;;
  saga)
    cat <<'TXT'
saga: the alarm twr-dev-saga-needs-human reads SagaNeedsHuman, which the state machine
publishes just before a human Fail state. Force RefundFailed with the refund drill
(runbook-checkout-saga.md, The Refund Path), with the session up and the drill applied:

  infra/scripts/session.sh up -- -var 'drill_environment={"seat-inventory":{"SEAT_INVENTORY_HOLD_DURATION":"PT10S"},"checkout":{"PAYMENT_GATEWAY_LATENCY":"PT15S"}}'
  export API=$(terraform -chdir=infra/live/session output -raw invoke_url)
  load-test/scripts/mint-tokens.sh 1
  load-test/scripts/saga-purchase.sh drill-$(date +%s) A1 0 tok_refund_error

The execution ends FAILED with RefundFailed after entering NeedsHumanRefundFailed, and the
inbox gets the twr-dev-saga-needs-human ALARM email within a few minutes, then OK. A
PaymentFailed (tok_decline) must NOT trigger it. Run session.sh up without the drill variable
afterwards.
TXT
    ;;
  *)
    echo "usage: alarm-drill.sh dlq|consumer|saga" >&2; exit 2 ;;
esac
