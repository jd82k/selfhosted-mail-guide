# Changelog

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
