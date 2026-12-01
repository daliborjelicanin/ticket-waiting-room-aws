#!/usr/bin/env bash
# drift.yml's issue (D15): one open issue labelled `drift` at most.
#   DRIFT=true   open it with summary.md, or comment the new summary on the open one
#   DRIFT=false  close the open one, if any, with a comment
#
#   GH_TOKEN=... DRIFT=true|false RUN_URL=... scripts/drift-issue.sh   (summary.md in cwd)
set -euo pipefail
: "${DRIFT:?true or false}" "${RUN_URL:?link to the run}"
repo=${GITHUB_REPOSITORY:?}

open=$(gh issue list --repo "$repo" --label drift --state open --json number --jq '.[0].number // empty')

if [[ "$DRIFT" == true ]]; then
  # shellcheck disable=SC2016  # the backticks are Markdown, not command substitution
  body=$(printf '%s\n\n%s\n\nFrom %s. Apply through `terraform.yml` (a dispatch on main), or revert the change made outside Terraform. A Lambda image update alone means `images.yml` recorded a digest that was never rolled out.\n' \
    "Foundation differs from the code." "$(cat summary.md)" "$RUN_URL")
  if [[ -n "$open" ]]; then
    gh issue comment "$open" --repo "$repo" --body "$body"
  else
    gh label create drift --repo "$repo" --color B60205 \
      --description "foundation differs from the code (drift.yml)" --force >/dev/null
    gh issue create --repo "$repo" --label drift --title "Drift: foundation differs from the code" --body "$body"
  fi
elif [[ -n "$open" ]]; then
  gh issue close "$open" --repo "$repo" --comment "No drift as of $RUN_URL."
else
  echo "no drift, no open drift issue"
fi
