#!/usr/bin/env bash
set -uo pipefail
# Update every compose stack in /srv. A failure in one stack is logged and
# does not stop the others; the unit still ends as failed so it shows up in
# `systemctl status srv-update` and `systemctl --failed`.
failed=0
for f in /srv/*/compose.yaml; do
  if docker compose -f "$f" pull -q && docker compose -f "$f" up -d --remove-orphans; then
    echo "updated: $f"
  else
    echo "UPDATE FAILED: $f" >&2
    failed=1
  fi
done
docker image prune -f || true
exit "$failed"
