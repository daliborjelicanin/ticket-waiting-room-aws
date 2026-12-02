#!/usr/bin/env bash
# The session's last step (D16): run the reconciliation task and exit with its verdict.
#
#   infra/scripts/reconcile.sh                      # every event with an order this session
#   EVENT_IDS=e1,e2 infra/scripts/reconcile.sh      # only these
#
# The reconciliation-task image, as a one-off Fargate task in the app subnets with the
# migration's security group (the database admits it): it counts SOLD seats in the seat table
# and reads both databases as the read-only role, then prints one line per event and a RESULT.
# Exit: the container's code (0 holds, 1 an invariant is violated, 2 could not check), or 3 if
# the task never ran. session.sh down runs it before the destroy; the destroy happens either way.
set -euo pipefail
[[ "${AWS_PROFILE:-}" == twr-dev || "${GITHUB_ACTIONS:-}" == true ]] || { echo "AWS_PROFILE is not twr-dev -- source infra/scripts/tf-env.sh first" >&2; exit 3; }
ENV_NAME=${TWR_ENV:-dev}
CLUSTER="twr-$ENV_NAME"
FAMILY="twr-$ENV_NAME-reconcile"
LOG_GROUP="/twr/$ENV_NAME/ecs/reconcile"
SSM="/twr/$ENV_NAME/foundation"

mask() { sed -E 's/[0-9]{12}/<account-id>/g; s/[a-z0-9-]+\.[a-z0-9]+\.[a-z0-9-]+\.rds\.amazonaws\.com/<rds-host>/g'; }
fail() { echo "reconcile: $*" >&2; exit 3; }
ssm() { aws ssm get-parameter --name "$SSM/$1" --query Parameter.Value --output text; }

aws ecs describe-task-definition --task-definition "$FAMILY" --query taskDefinition.revision --output text >/dev/null 2>&1 \
  || fail "no task definition $FAMILY: the session needs enable_db and the reconciliation-task image"
subnets=$(ssm network/app_subnet_ids)
sg=$(ssm network/sg/migrate)

overrides='{"containerOverrides":[]}'
if [[ -n "${EVENT_IDS:-}" ]]; then
  overrides=$(jq -cn --arg ids "$EVENT_IDS" '{containerOverrides: [{name: "reconcile", environment: [{name: "EVENT_IDS", value: $ids}]}]}')
fi

started=$(date +%s)
task=$(aws ecs run-task --cluster "$CLUSTER" --task-definition "$FAMILY" --launch-type FARGATE --count 1 \
  --started-by reconcile.sh --overrides "$overrides" \
  --network-configuration "awsvpcConfiguration={subnets=[$subnets],securityGroups=[$sg],assignPublicIp=DISABLED}" \
  --query 'tasks[0].taskArn' --output text)
[[ "$task" == arn:* ]] || fail "run-task started nothing"
id=${task##*/}
echo "reconcile: task $id started, waiting for it to stop"
aws ecs wait tasks-stopped --cluster "$CLUSTER" --tasks "$task" || fail "task $id did not stop within 10 minutes"

# shellcheck disable=SC2016  # the backticks are a JMESPath literal
read -r code reason < <(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$task" \
  --query 'tasks[0].[containers[?name==`reconcile`]|[0].exitCode, stoppedReason]' --output text)

echo "--- report ($LOG_GROUP, stream reconcile/reconcile/$id)"
aws logs get-log-events --log-group-name "$LOG_GROUP" --log-stream-name "reconcile/reconcile/$id" --start-from-head \
  --query 'events[].message' --output text 2>/dev/null | tr '\t' '\n' | mask || echo "(no log stream: the container never started)"
echo "---"

if [[ "$code" =~ ^[0-9]+$ ]]; then
  echo "reconcile: exit $code after $(($(date +%s) - started)) s"
  exit "$code"
fi
echo "reconcile: the container never ran: $reason" | mask >&2
exit 3
