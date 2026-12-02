#!/usr/bin/env bash
# The "0 double-sold seats" check for one event (D16). Phase 1 ran it from the operator's
# machine against a public RDS host as the master user; in Phase 2 the database is private and
# the check is the reconciliation task, run inside the VPC as a read-only role. This keeps the
# old command working:
#
#   load-test/scripts/invariants.sh <eventId>        # = EVENT_IDS=<eventId> infra/scripts/reconcile.sh
#
# After `source infra/scripts/tf-env.sh`, with the session up. Exit: reconcile.sh's.
set -euo pipefail
EVENT=${1:?event id}
EVENT_IDS="$EVENT" exec "$(dirname "$0")/../../infra/scripts/reconcile.sh"
