# Operations Cheat Sheet

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

## 21. Day-to-Day Operations Cheat Sheet

```bash
# Service status
docker ps --format '{{.Names}}\t{{.Status}}'
ss -lntup | grep -E ':(25|80|443|465|587|993|995|4190|8080|3000)\b'
free -h; docker stats --no-stream

# Stalwart logs
docker logs --since 30m stalwart 2>&1 | grep -viE 'metrics-collected|task-scheduled'
docker logs -f stalwart 2>&1 | grep -E 'acme\.|dns\.record'          # certificates and DNS
docker logs --since 1h stalwart 2>&1 | grep -E 'delivery|queue'        # delivery
# Sending problems (check every few days): relay login failures (e.g. wrong MXroute password), bounces, rate limits hit
docker logs --since 3d stalwart 2>&1 | grep -E 'delivery\.(auth-failed|dsn-perm-fail|rate-limit-exceeded)'

# DNS (Unbound, Section 6.2)
systemctl is-active unbound
dig @127.0.0.1 -p 5335 +short 2.0.0.127.zen.spamhaus.org        # should return 127.0.0.2 etc.; 127.255.255.254 = refused
docker logs --since 1h stalwart 2>&1 | grep -i 'cannot validate DNSSEC'   # should print nothing

# Certificate expiry
for h in mail.example.com:993 mta.example.com:25; do
  echo | openssl s_client -connect $h -starttls smtp -servername ${h%%:*} 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null \
  || echo | openssl s_client -connect $h -servername ${h%%:*} 2>/dev/null | openssl x509 -noout -enddate
done
~/.acme.sh/acme.sh --list

# Backups and updates
systemctl list-timers 'srv-*'
journalctl -u srv-backup --since -2d --no-pager | tail
journalctl -u srv-backup --since -30d --no-pager | grep 'stalwart downtime'   # downtime of each backup
set -a; . /etc/restic/env; set +a; restic snapshots
du -sh /srv /var/backups/restic; df -h /
```

Memory reference (1 GB):
- Measured for the whole stack: used about 570 MiB, available about 380 MiB; of that, Unbound is about 30 MB (cache limits 8 MB + 16 MB) and Bulwark about 156 MiB.
- A few hundred MiB of rarely used pages in swap is normal. Only if available stays very low and swap keeps growing do you need to shrink the RocksDB cache or put a memory limit on Bulwark.

---

[← Spam Filter Training](spam-training.md) | [Contents](../README.md#guide-contents) | [Troubleshooting →](troubleshooting.md)
