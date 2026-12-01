#!/usr/bin/env bash
# The deployed image digest per Gradle module, as the JSON map Terraform takes in
# TF_VAR_image_digests (D15): read from SSM /twr/<env>/images/*, where images.yml records them.
# Resolved at dispatch, so the plan shows exactly which image runs.
#
#   TF_VAR_image_digests=$(infra/scripts/image-digests.sh)
#   OVERRIDES='{"seat-inventory-service":"sha256:..."}' infra/scripts/image-digests.sh   # a rollback
#
# OVERRIDES (optional) replaces single entries: session.yml's digest inputs. Each value is
# checked for the sha256:<64 hex> shape here, before Terraform sees it.
set -euo pipefail
env=${TF_VAR_env:-dev}

current=$(aws ssm get-parameters-by-path --path "/twr/$env/images" \
  --query 'Parameters[].[Name,Value]' --output json |
  jq -c 'map({key: (.[0] | split("/") | last), value: .[1]}) | from_entries')

over=${OVERRIDES:-}
[[ -n "$over" ]] || over='{}'
jq -c --argjson over "$over" '
  ($over | to_entries | map(select(.value != "")) | from_entries) as $o
  | if ($o | to_entries | all(.value | test("^sha256:[0-9a-f]{64}$"))) then . + $o
    else error("an override is not sha256:<64 hex>") end' <<<"$current"
