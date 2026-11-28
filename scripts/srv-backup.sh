#!/usr/bin/env bash
set -euo pipefail
set -a; . /etc/restic/env; set +a

COMPOSE=/srv/stalwart/compose.yaml
start_stalwart() { docker compose -f "$COMPOSE" start stalwart; }

# 1. Stalwart data: the only step that needs downtime, so RocksDB is consistent
T0=$(date +%s)
docker compose -f "$COMPOSE" stop stalwart
trap start_stalwart EXIT
restic backup --tag daily --tag stalwart /srv/stalwart
start_stalwart
trap - EXIT
echo "stalwart downtime $(( $(date +%s) - T0 ))s"

# 2. Everything else, with Stalwart running again
restic backup --tag daily --tag config --exclude /srv/stalwart /srv /etc/nginx /root/.acme.sh \
  /etc/unbound /etc/default/unbound /etc/systemd/system/docker.service.d

restic forget --prune --keep-daily 7 --keep-weekly 4 --keep-monthly 6
if [ "$(date +%u)" = 7 ]; then
  restic check --read-data-subset=5%
fi

chgrp -R nasbackup /var/backups/restic
chmod -R g+rX,o-rwx /var/backups/restic
