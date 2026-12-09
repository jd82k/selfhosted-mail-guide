# Backup and Restore

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

## 19. Step 16: Backups (restic + NAS) and Docker Auto-Updates

### Layout

- **Backup**: daily at 03:30 (server timezone UTC), restic backs up to the local `/var/backups/restic`.
  - What's backed up: `/srv`, `/etc/nginx`, `/root/.acme.sh`, plus the Unbound config (`/etc/unbound`, `/etc/default/unbound`, `/etc/systemd/system/docker.service.d`)
  - Two passes: Stalwart is stopped, only `/srv/stalwart` is backed up (so RocksDB is consistent), and Stalwart starts again right away; everything else is backed up while it runs. Downtime covers only what must be stopped, and each run logs its downtime in seconds.
  - During the downtime, incoming mail is retried by the sending servers and isn't lost; clients disconnect briefly and reconnect on their own.
  - Retention: 7 daily, 4 weekly, 6 monthly; every Sunday an extra check reads 5% of the data.
- **NAS at home (Debian)**: pulls the repository home daily over SSH + rsync, stores each day in a dated directory (unchanged files are hard links and take almost no extra space), keeps 30 days, and checks it with `restic check`. The SSH access on the server is read-only and can't delete anything on the NAS; even if the server is compromised and the local repository wiped, the earlier dated directories on the NAS are unaffected.
- **Updates**: every Sunday at 04:30, pull new images used by `/srv/*/compose.yaml`, recreating only containers that have updates.
- Backup and update share one flock lock, so they never run at the same time.

### 19.1 Server Setup

```bash
apt install -y restic rsync python3      # the rsync package ships /usr/bin/rrsync (needed for the NAS pull), which depends on python3

mkdir -p /etc/restic /var/cache/restic
openssl rand -base64 32 > /etc/restic/password
cat > /etc/restic/env <<'EOT'
RESTIC_PASSWORD_FILE=/etc/restic/password
RESTIC_REPOSITORY=/var/backups/restic
RESTIC_CACHE_DIR=/var/cache/restic
EOT
chown -R root:root /etc/restic
chmod 700 /etc/restic /var/cache/restic
chmod 600 /etc/restic/env /etc/restic/password

# Read-only account for the NAS
useradd -r -m -d /home/nasbackup -s /bin/sh nasbackup
mkdir -p /home/nasbackup/.ssh && touch /home/nasbackup/.ssh/authorized_keys
chown -R nasbackup:nasbackup /home/nasbackup/.ssh
chmod 700 /home/nasbackup/.ssh && chmod 600 /home/nasbackup/.ssh/authorized_keys

# Initialize the local repository
mkdir -p /var/backups/restic
set -a; . /etc/restic/env; set +a
restic init
chgrp -R nasbackup /var/backups/restic && chmod -R g+rX,o-rwx /var/backups/restic
```

⚠️ **Keep a separate copy of the contents of `/etc/restic/password`**, e.g. in your password manager. Lose it and none of the backups can be decrypted.

`/usr/local/sbin/srv-backup`:

File: [`scripts/srv-backup.sh`](../scripts/srv-backup.sh). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/scripts/srv-backup.sh -o /usr/local/sbin/srv-backup
chmod 700 /usr/local/sbin/srv-backup
```

`/usr/local/sbin/srv-update`:

File: [`scripts/srv-update.sh`](../scripts/srv-update.sh). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/scripts/srv-update.sh -o /usr/local/sbin/srv-update
chmod 700 /usr/local/sbin/srv-update
```

```bash
chmod 700 /usr/local/sbin/srv-backup /usr/local/sbin/srv-update
```

Unit files: [`configs/systemd/`](../configs/systemd/).

systemd units:
```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/systemd/srv-backup.service -o /etc/systemd/system/srv-backup.service
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/systemd/srv-backup.timer -o /etc/systemd/system/srv-backup.timer
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/systemd/srv-update.service -o /etc/systemd/system/srv-update.service
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/systemd/srv-update.timer -o /etc/systemd/system/srv-update.timer
systemctl daemon-reload
systemctl enable --now srv-backup.timer srv-update.timer

systemctl start srv-backup.service && journalctl -u srv-backup -n 30 --no-pager
restic snapshots                                 # two per day: stalwart and config
systemctl list-timers 'srv-*'
```

**Will the downtime grow?** Yes, but it depends mostly on how much data was added or changed that day, not on total mailbox size. RocksDB never modifies files once written, and restic only compares time and size for unchanged files, so a normal day takes a few seconds. It gets noticeably longer on the first backup, on a day with a lot of incoming mail, or when RocksDB's background compaction rewrites a batch of files. Each run's downtime is in the log:
```bash
journalctl -u srv-backup --since -30d --no-pager | grep 'stalwart downtime'
```
If it regularly exceeds a minute or two, consider a two-phase approach: rsync `/srv/stalwart/data` to a staging directory while Stalwart runs, stop it and rsync again to copy only the differences, start Stalwart, then back up the staging directory with restic. The cost is disk space for an extra copy of the data. This guide hasn't tested that approach; it's only an idea.

### 19.2 NAS Side (Debian)

**Why not just mirror with `rsync --delete`**: with a single mirror, if the server is compromised and the local repository is deleted or corrupted, the NAS's next pull faithfully deletes and corrupts too, and the backup is gone. So the NAS pulls into a **new dated directory** every day and compares against the previous day with `--link-dest`: unchanged files become hard links (no extra space), only changed files are downloaded. Whatever happens on the server, the older dated directories remain. Also:
- After pulling, it checks first (`config` exists, `restic check` passes). **If the check fails, nothing is rotated and no old directory is deleted**, so you never lose an existing backup.
- The server backs up at 03:30 and the NAS pulls at 04:30. If a pull ever overlaps a prune still running on the server and gets an incomplete repository, `restic check` catches it and the next day's pull tries again.
- Works on plain disks, no btrfs/ZFS snapshots needed.
- The script takes a lock (`flock`) first: if cron and a manual run overlap, the later one exits instead of deleting the `.partial-*` directory the other is pulling into.
- Don't add `--inplace` to rsync: hard-linked files are shared by all the dated directories, so rewriting one in place changes it in every date. The default "write a temp file then rename" is safe.

```bash
# On the NAS (root)
apt install rsync restic                  # rsync for pulling, restic for checking and restoring
ssh-keygen -t ed25519 -N '' -f ~/.ssh/mta_backup
cat ~/.ssh/mta_backup.pub
```
```bash
# On the server (replace AAAA... with the public key printed above)
echo 'command="/usr/bin/rrsync -ro /var/backups/restic",restrict ssh-ed25519 AAAA... nas' >> /home/nasbackup/.ssh/authorized_keys
```
```bash
# Back on the NAS: store a copy of the restic password (same content as /etc/restic/password on the server) for restic check
install -m 600 /dev/null /root/.mta-restic-password
nano /root/.mta-restic-password           # paste the password, save
```

`/usr/local/sbin/pull-mta-backup` (on the NAS; replace `<SSH_PORT>` and `<NAS_PATH>` with your own):

File: [`scripts/pull-mta-backup.sh`](../scripts/pull-mta-backup.sh). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/scripts/pull-mta-backup.sh -o /usr/local/sbin/pull-mta-backup
chmod 700 /usr/local/sbin/pull-mta-backup
nano /usr/local/sbin/pull-mta-backup   # replace the example names/IPs with yours
```
```bash
chmod 700 /usr/local/sbin/pull-mta-backup
/usr/local/sbin/pull-mta-backup           # run once by hand (the first time it asks whether to trust the server's SSH fingerprint; answer yes)
ls <NAS_PATH>/mta-restic/                  # should show a directory with today's date
restic -r <NAS_PATH>/mta-restic/$(date +%F) snapshots   # should list snapshots
```

Schedule: on the NAS, `crontab -e` and add one line, timed after the server's 03:30 UTC. cron uses the NAS's local timezone; the example assumes the NAS is on UTC, otherwise convert:
```cron
# Pull once a day at 04:30, log to /var/log/mta-backup-pull.log
30 4 * * * /usr/local/sbin/pull-mta-backup >> /var/log/mta-backup-pull.log 2>&1
```

- Glance at the log every few days: `tail /var/log/mta-backup-pull.log` should have one `OK` line per day. If it fails several days in a row, find out why (server down, SSH port changed, repository being modified during the pull, etc.).
- Space: the first day is a full copy; after that each day only adds new data, so 30 copies are usually only slightly bigger than one. Check with `du -sh <NAS_PATH>/mta-restic` (hard links are counted once).
- Restore from the newest dated directory; if that one is bad (e.g. a corrupted repository pulled after the server was compromised), use an older one.
- You can run a deeper check by hand weekly: `restic -r <NAS_PATH>/mta-restic/<date> check --read-data-subset=10%`.

### 19.3 Restore

```bash
set -a; . /etc/restic/env; set +a
restic snapshots
docker compose -f /srv/stalwart/compose.yaml stop
restic restore latest --tag stalwart --target / --include /srv/stalwart
docker compose -f /srv/stalwart/compose.yaml start
# Restore a single file only:
restic restore latest --tag config --target /tmp/r --include /etc/nginx/conf.d/mail.example.com.conf
# Restoring Unbound on a new machine (Section 6.2): apt install unbound first, restore the config, then mask unbound-resolvconf
restic restore latest --tag config --target / --include /etc/unbound/unbound.conf.d/stalwart.conf --include /etc/default/unbound --include /etc/systemd/system/docker.service.d
systemctl mask --now unbound-resolvconf.service; systemctl daemon-reload; systemctl restart unbound
```

---

[← Server-Side Unified Signature](signature.md) | [Contents](../README.md#guide-contents) | [Spam Filter Training →](spam-training.md)
