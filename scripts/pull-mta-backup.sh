#!/usr/bin/env bash
# Pull the server's restic repository into a new dated directory every day, hard-linking unchanged files to the previous day; keep KEEP days
set -euo pipefail
# Only one pull at a time (if cron and a manual run overlap, the later one exits)
exec 9>/run/lock/pull-mta-backup.lock
flock -n 9 || { echo "$(date) another pull is already running, skipping"; exit 0; }
SSH_PORT=<SSH_PORT>
DEST=<NAS_PATH>/mta-restic                # contains dated directories like 2026-01-01
KEEP=30                                   # days to keep
export RESTIC_PASSWORD_FILE=/root/.mta-restic-password

TODAY=$(date +%F)
mkdir -p "$DEST"
PREV=$(ls -1d "$DEST"/20??-??-?? 2>/dev/null | grep -v "/$TODAY$" | tail -1 || true)
WORK="$DEST/.partial-$TODAY"
rm -rf "$DEST"/.partial-*                # clean up leftovers from earlier failed runs

# 1. Pull: read-only account; --link-dest turns unchanged files into hard links
rsync -a ${PREV:+--link-dest="$PREV"} \
  -e "ssh -i /root/.ssh/mta_backup -p $SSH_PORT" \
  nasbackup@mta.example.com: "$WORK/"

# 2. Check: stop here on failure, leaving every old directory untouched
[ -f "$WORK/config" ] || { echo "$(date) pulled data is not a restic repository, stopping"; exit 1; }
restic -r "$WORK" check --no-cache || { echo "$(date) restic check failed, keeping $WORK for inspection"; exit 1; }

# 3. Only after passing: promote it, and delete dated directories older than KEEP days
rm -rf "$DEST/$TODAY"
mv "$WORK" "$DEST/$TODAY"
ls -1d "$DEST"/20??-??-?? | head -n -"$KEEP" | xargs -r rm -rf
echo "$(date) OK $TODAY, $(ls -1d "$DEST"/20??-??-?? | wc -l) copies kept"
