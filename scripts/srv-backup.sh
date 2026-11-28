#!/usr/bin/env bash
set -euo pipefail
set -a; . /etc/restic/env; set +a

COMPOSE=/srv/stalwart/compose.yaml
start_stalwart() { docker compose -f "$COMPOSE" start stalwart; }

docker compose -f "$COMPOSE" stop stalwart
trap start_stalwart EXIT
restic backup --tag daily /srv /etc/nginx /root/.acme.sh \
  /etc/unbound /etc/default/unbound /etc/systemd/system/docker.service.d
start_stalwart
trap - EXIT

restic forget --prune --keep-daily 7 --keep-weekly 4 --keep-monthly 6
if [ "$(date +%u)" = 7 ]; then
  restic check --read-data-subset=5%
fi

chgrp -R nasbackup /var/backups/restic
chmod -R g+rX,o-rwx /var/backups/restic
