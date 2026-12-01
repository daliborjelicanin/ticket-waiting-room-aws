#!/usr/bin/env bash
# The session reaper's decision (D15, D17), run hourly by session-reaper.yml: destroy the
# session once its expires_at has passed, and never before.
#
#   infra/scripts/session-reap.sh            # with the session root initialised
#   DRY_RUN=1 infra/scripts/session-reap.sh  # say what it would do
#
#   no session resources in the state     nothing to do (a stray expires_at is deleted)
#   expires_at in the future              nothing to do: a working session is never killed
#   expires_at passed, or missing         session.sh down: a session nobody dated is forgotten
#
# Extending a session is running `session.sh up` again (session.yml with a new `hours`),
# never disabling the reaper.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT="$HERE/../live/session"
PARAM="/twr/${TF_VAR_env:-dev}/session/expires_at"

# Managed resources only: the root's data sources are in the state even when nothing is up.
resources=$(terraform -chdir="$ROOT" state list 2>/dev/null | grep -c -v -E '(^|\.)data\.' || true)
expires=$(aws ssm get-parameter --name "$PARAM" --query Parameter.Value --output text 2>/dev/null || true)
now=$(date -u +%s)

if ((resources == 0)); then
  echo "reaper: no session resources"
  if [[ -n "$expires" && "${DRY_RUN:-}" != 1 ]]; then
    aws ssm delete-parameter --name "$PARAM" && echo "reaper: deleted the stray expires_at ($expires)"
  fi
  exit 0
fi

if [[ -n "$expires" ]] && ((now < $(date -u -d "$expires" +%s))); then
  echo "reaper: $resources session resources, expires_at $expires, $(( ($(date -u -d "$expires" +%s) - now) / 60 )) min left: keep"
  exit 0
fi

echo "reaper: $resources session resources, expires_at ${expires:-missing}: destroying"
[[ "${DRY_RUN:-}" == 1 ]] && { echo "reaper: DRY_RUN, nothing destroyed"; exit 0; }
AUTO_APPROVE=1 exec "$HERE/session.sh" down
