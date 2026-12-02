#!/usr/bin/env bash
# How long a service's tasks took to start (D7 AOT spike): Spring Boot's own "Started ... in X
# seconds (process running for Y)" line from each task's log stream since a moment, with the
# image digest the task ran, so two images on the same task size compare side by side.
#
#   infra/scripts/startup-times.sh <service> <since: e.g. "2026-12-02T10:00:00Z">
#
# After `source infra/scripts/tf-env.sh`. Prints stream ids, digests (short) and seconds only.
set -euo pipefail
SVC=${1:?service, e.g. seat-inventory}
SINCE=${2:?since, e.g. 2026-12-02T10:00:00Z}
group="/twr/${TF_VAR_env:-dev}/ecs/$SVC"
since_ms=$(( $(date -u -d "$SINCE" +%s) * 1000 ))

echo "== $group, Spring's own start line per task since $SINCE"
aws logs filter-log-events --log-group-name "$group" --start-time "$since_ms" \
  --filter-pattern '"Started" "seconds (process running for"' \
  --query 'events[].[logStreamName,message]' --output text |
  sed -E 's/.*\/([0-9a-f]{32})\t.* in ([0-9.]+) seconds \(process running for ([0-9.]+)\).*/\1 \2 \3/' |
  while read -r task context process; do
    td=$(aws ecs describe-tasks --cluster "twr-${TF_VAR_env:-dev}" --tasks "$task" \
      --query 'tasks[0].containers[0].image' --output text 2>/dev/null | grep -o 'sha256:[0-9a-f]\{12\}' || echo "(task gone)")
    printf '  task %s  image %-19s  context %6ss  JVM %6ss\n' "${task:0:8}" "$td" "$context" "$process"
  done
