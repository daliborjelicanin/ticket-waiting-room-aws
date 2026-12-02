#!/usr/bin/env bash
# The WAF proof (slice 5, D6): targeted requests at each buyer rule, each of which must block
# under its own name. Only the buyer-entry paths are hit (POST queue join), with an event id
# that exists nowhere, so nothing is written. Then waf-logs.sh attributes every block.
#
#   load-test/scripts/waf-proof.sh [bot|credential|flood|all]     # default all
#
# After `source infra/scripts/tf-env.sh`, with the session up and enable_waf (session.sh up
# does both). Prints status codes and counts only, never the URL (its host is the API id).
#
#   bot         curl's own User-Agent: Bot Control (enforced, COMMON) blocks a non-browser
#               client on the entry paths. Expect 403 from the first request.
#   credential  one Authorization value, faster than a person: credential-guard (30 per 60 s
#               per header). Expect 401 from the service until WAF's rate count catches up
#               (up to about a minute), then 403.
#   flood       one address, many credentials: flood-guard (300 per 60 s per IP). Same shape.
#
# The rate phases send a browser User-Agent so that Bot Control lets the requests through to
# be counted: what is under test is the rate rule, which sees every request either way.
# anonymous-ip cannot be provoked from a residential address; run the `bot` probe's single
# request from AWS CloudShell (an AWS address, which the list labels as a hosting provider)
# and read waf-logs.sh for AWSManagedRulesAnonymousIpList (load-test/README.md).
set -uo pipefail
PHASE=${1:-all}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)/infra/live/session
url=$(terraform -chdir="$ROOT" output -raw invoke_url 2>/dev/null) || { echo "no invoke_url: is the session up?" >&2; exit 2; }
event="waf-proof-$(date -u +%s)"
join="$url/events/$event/queue"
browser='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)

post() { # user-agent, authorization -> status code
  curl -sS -o /dev/null -w '%{http_code}' --max-time 10 -X POST -A "$1" -H "Authorization: $2" "$join" 2>/dev/null || echo 000
}

# Sends at about $2 requests a second for up to $3 seconds, stopping once WAF has blocked 10.
burst() { # label, per-second, max-seconds, authorization-mode (same|unique)
  local label=$1 rate=$2 limit=$3 mode=$4 sent=0 blocked=0 codes=() end=$((SECONDS + $3)) auth
  auth="Bearer waf-proof-$label-$(date +%s)"
  # Each second's requests go out in parallel: one after another, a request's round trip caps
  # the rate below flood-guard's limit (found 2026-12-02: ~220 a minute against 300).
  local batch
  while ((SECONDS < end && blocked < 10)); do
    batch=$(for ((i = 0; i < rate; i++)); do
      [[ "$mode" == unique ]] && auth="Bearer waf-proof-$label-$RANDOM$RANDOM"
      post "$browser" "$auth" &
    done; wait)
    for code in $(fold -w3 <<<"$batch"); do
      codes+=("$code"); sent=$((sent + 1)); [[ "$code" == 403 ]] && blocked=$((blocked + 1))
    done
    sleep 1
  done
  printf '  %s: %d sent; ' "$label" "$sent"
  printf '%s\n' "${codes[@]}" | sort | uniq -c | awk '{printf "%s x%s  ", $2, $1}'
  if ((blocked > 0)); then echo "-> blocked after $((sent - blocked)) allowed"; else echo "-> NOT blocked within ${limit}s"; return 1; fi
}

fail=0
echo "WAF proof from $started, event $event (exists nowhere)"
if [[ "$PHASE" == all || "$PHASE" == bot ]]; then
  bot_codes=$(for _ in 1 2 3 4 5; do post "curl/8" "Bearer waf-proof-bot"; echo; done | sort | uniq -c | awk '{printf "%s x%s  ", $2, $1}')
  echo "  bot: curl User-Agent, 5 requests: $bot_codes"
  [[ "$bot_codes" == "403 x5  " ]] || fail=1
fi
if [[ "$PHASE" == all || "$PHASE" == credential ]]; then
  burst credential 2 150 same || fail=1    # ~120 a minute on one header, limit 30
fi
if [[ "$PHASE" == all || "$PHASE" == flood ]]; then
  burst flood 10 150 unique || fail=1      # ~500 a minute from one address, limit 300
fi
echo
echo "Attribute every block by rule in about 5 minutes (WAF's S3 delivery):"
echo "  load-test/scripts/waf-logs.sh $started"
echo "Expect BLOCK under <acl>-bot-control/…, credential-guard and flood-guard, each on POST /events/{id}/queue."
exit "$fail"
