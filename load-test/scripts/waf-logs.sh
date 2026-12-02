#!/usr/bin/env bash
# What the WAF did, from its own logs (D6): every request since a moment, grouped by final
# action and the rule that decided it (a managed group's own rule included), then the buyer
# labels seen. The proof that each buyer rule blocks under its own name.
#
#   load-test/scripts/waf-logs.sh <since: date -u string, e.g. "2026-12-02T10:00:00Z">
#
# After `source infra/scripts/tf-env.sh`. WAF delivers to S3 in batches about every 5 minutes,
# so run it a few minutes after the traffic. Prints no client address and no host: the clientIp
# field is never read (it is the operator's address, CLAUDE.md Secrets).
set -euo pipefail
SINCE=${1:?since, e.g. 2026-12-02T10:00:00Z}
since_ms=$(( $(date -u -d "$SINCE" +%s) * 1000 ))
bucket=$(aws ssm get-parameter --name /twr/dev/foundation/waf/log_bucket_arn --query Parameter.Value --output text | sed 's|.*:::||')

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
aws s3 sync "s3://$bucket/AWSLogs/" "$work" --exclude '*' --include "*/$(date -u -d "$SINCE" +%Y/%m/%d)/*" --quiet
aws s3 sync "s3://$bucket/AWSLogs/" "$work" --exclude '*' --include "*/$(date -u +%Y/%m/%d)/*" --quiet

find "$work" -name '*.gz' -exec zcat {} + 2>/dev/null |
  jq -c --argjson since "$since_ms" 'select(.timestamp >= $since) | {
      action,
      rule: (if .terminatingRuleId == "Default_Action" then "Default_Action"
             else .terminatingRuleId + ([.ruleGroupList[]? | select(.terminatingRule != null) | "/" + .terminatingRule.ruleId] | first // "")
             end),
      method: .httpRequest.httpMethod,
      path: (.httpRequest.uri | sub("/events/[^/]+"; "/events/{id}")),
      labels: [.labels[]?.name | select(test("buyer|bot|anonymous|rate"; "i")) | sub(".*:"; "")]
    }' > "$work/requests.jsonl"

echo "requests since $SINCE: $(wc -l < "$work/requests.jsonl")"
echo "== by final action and the rule that decided it"
jq -r '"\(.action)\t\(.rule)"' "$work/requests.jsonl" | sort | uniq -c | sort -rn
echo "== blocked requests by path"
jq -r 'select(.action == "BLOCK") | "\(.method) \(.path)\t\(.rule)"' "$work/requests.jsonl" | sort | uniq -c | sort -rn
echo "== labels on buyer-entry requests (last segment)"
jq -r '.labels[]' "$work/requests.jsonl" | sort | uniq -c | sort -rn | head -20
