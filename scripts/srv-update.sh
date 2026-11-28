#!/usr/bin/env bash
set -euo pipefail
for f in /srv/*/compose.yaml; do
  docker compose -f "$f" pull -q
  docker compose -f "$f" up -d --remove-orphans
done
docker image prune -f
