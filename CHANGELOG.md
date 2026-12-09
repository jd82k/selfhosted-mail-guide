# Changelog

## 2026-12-09

- New part: [Spam Filter Training](docs/spam-training.md) (Section 20), between Backup and Operations; Operations Cheat Sheet and Pitfalls are now Sections 21 and 22. `scripts/train-spam.py` gives Stalwart's classifier its first 100+ spam and ham samples from the mailbox's own mail, reviewed in an Excel workbook, tops up spam from untroubled.org's public collection, and exports the samples for a later retrain.
- nginx: `quic_bpf on;` in `nginx.conf`, so HTTP/3 connections survive a phone changing network instead of stalling for tens of seconds. The first start after setup is now a `restart`, since a reload doesn't apply it. On an existing server: `sed -i '/^worker_processes/a quic_bpf on;' /etc/nginx/nginx.conf && nginx -t && systemctl restart nginx`.
- nginx: new `conf.d/02-compression.conf` turns on gzip for text on every site.
- nginx: optional Cloudflare proxy support, installed but unused: `nginx-cloudflare-ips` with a weekly timer keeps Cloudflare's IP ranges current, and a site opts in with `include snippets/cloudflare-only.conf;`. Mail names stay grey cloud ([Installation](docs/installation.md#5-step-3-nginx-nginxorg-mainline-and-shared-config)).

## 2026-12-07

- `srv-update`: a failed `pull` or `up` in one stack no longer stops the loop, so later stacks (e.g. Stalwart after Bulwark) still update. Each stack logs `updated:` or `UPDATE FAILED:`, and the unit still exits as failed if any stack failed.
- Stalwart is now documented as upgraded automatically by `srv-update` every Sunday at 04:30, like every other stack in `/srv`. This corrects the 2026-11-30 note and the installation guide, which said upgrades happen only when you pull by hand. Recovery from a bad release is a restore from the 03:30 backup ([Installation](docs/installation.md)).

## 2026-11-30

- `autoconfig`, `autodiscover` and `mta-sts` no longer show Stalwart's web admin. They now have their own nginx server that passes only the client-setup files and the MTA-STS policy, and returns 404 for everything else (`mail.example.com.conf`, `mail.client.com.conf`). The MTA-STS policy is still served over HTTPS, as RFC 8461 requires.
- Stalwart's image tag is now `latest` instead of `v1`. Read the release notes and back up before each `docker compose pull`.

## 2026-11-28 (Bulwark settings page)

- Bulwark's "Use your mail in other apps" page showed `mail.example.com` for customer domains. nginx now answers Stalwart's autoconfig request per address domain from the static XML ([18.5](docs/multi-domain.md#185-nginx-static-autoconfig-and-sites)); new `01-autoconfig-map.conf` and `autoconfig-per-domain.conf`.
- Customer autoconfig XML now includes CalDAV and CardDAV addresses.

## 2026-11-28 (backup fixes)

- `srv-backup`: Stalwart is now stopped only while `/srv/stalwart` is backed up; the rest is backed up after it restarts. Each run logs `stalwart downtime Ns`. Snapshots are tagged `stalwart` and `config`; restore commands updated.
- `pull-mta-backup`: added a `flock` lock so overlapping runs can't delete each other's `.partial-*` directory.
- Documented that backup downtime grows with daily changes, and how to check it.

## 2026-11-28

- Split the single-page guide into `docs/` parts with previous/next navigation.
- Moved server files out of the text into `configs/`, `scripts/` and `sieve/`; the docs link to them and give a `curl` command to download each one.
- The test checklist (Step 15) is now at the end of [Outbound Relay and Testing](docs/outbound-relay.md).

## 2026-11-28 (initial release)

- First public English version of the guide.
