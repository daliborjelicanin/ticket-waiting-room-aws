#!/usr/bin/env bash
# After session.sh up (D15, D23): is the session serving? No test users, no tokens, nothing
# written, so it is safe on every run and from CI.
#
#   infra/scripts/smoke.sh        # with the session root initialised and credentials set
#
#   1. Every ECS service in the session cluster: desired > 0, running == desired, and its
#      primary deployment COMPLETED (session.sh's applies already waited for steady state;
#      this catches a task that has since died).
#   2. Through the edge, an anonymous GET to each HTTP service's route must be 401. API
#      Gateway's /{proxy+} has no authorizer, so a 401 comes from the service's own JWT check:
#      the request crossed API Gateway, WAF, the VPC link, the ALB rule and the target group.
#      A 404 is a missing route, 403 the WAF, 503 no healthy target.
#
# Prints paths and codes only, never the URL (its host is the REST API id).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT="$HERE/../live/session"
CLUSTER=${CLUSTER:-twr-${TF_VAR_env:-dev}}
fail=0

echo "== ECS services in $CLUSTER"
arns=$(aws ecs list-services --cluster "$CLUSTER" --query 'serviceArns' --output text)
if [[ -z "$arns" || "$arns" == None ]]; then
  echo "  FAIL no services"; fail=1
else
  # shellcheck disable=SC2086,SC2016  # one word per ARN; the backticks are JMESPath
  while read -r name desired running rollout; do
    if ((desired > 0 && running == desired)) && [[ "$rollout" == COMPLETED ]]; then
      echo "  ok   $name $running/$desired"
    else
      echo "  FAIL $name $running/$desired, deployment $rollout"; fail=1
    fi
  done < <(aws ecs describe-services --cluster "$CLUSTER" --services $arns \
    --query 'services[].[serviceName,desiredCount,runningCount,deployments[?status==`PRIMARY`]|[0].rolloutState]' \
    --output text)
fi

echo "== edge: anonymous GET per service must be 401 (the service's own JWT check)"
url=$(terraform -chdir="$ROOT" output -raw invoke_url 2>/dev/null) || { echo "  FAIL no invoke_url output"; exit 1; }
for path in /events/smoke/queue /events/smoke/seats/A1 /orders/smoke/tickets /orders/smoke; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$url$path" 2>/dev/null || echo 000)
  if [[ "$code" == 401 ]]; then
    echo "  ok   $path -> $code"
  else
    echo "  FAIL $path -> $code (expected 401)"; fail=1
  fi
done

((fail == 0)) && echo "SMOKE: ok" || echo "SMOKE: failed"
exit "$fail"
