# Troubleshooting

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

## 21. Pitfalls

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | Still shows the wizard after saving and refreshing | Stalwart doesn't restart itself after saving | Save once, then `docker compose restart stalwart` |
| 2 | Log says `Only one console tracer is allowed`, anti-spam rules not active | The wizard was saved twice, creating two Console tracers | Delete one tracer, then Reload settings |
| 3 | Admin login fails with `Unknown client id` | The OAuth public URL defaults to the hostname `mta.example.com`, which doesn't match the URL you're using | Set `STALWART_PUBLIC_URL=https://mail.example.com` in compose; for the first login, use `https://mta.example.com/admin` while nginx is stopped |
| 4 | Stalwart and nginx fight over 443 | Stalwart ships with an https listener on 443 | Delete that listener; stop nginx while you do it |
| 5 | 587 Connection refused | New or changed listeners need a restart | `docker compose restart stalwart` |
| 6 | Automatic certificate in the wizard fails | It uses TLS-ALPN-01, which needs exclusive use of 443 | Turn it off in the wizard and configure DNS-01 in the admin afterwards |
| 7 | Worried that choosing Cloudflare in the wizard writes wrong records | It immediately publishes `spf mx -all` and `p=reject` | Choose Manual in the wizard; uncheck spf/dmarc in the admin first, then enable automatic management |
| 8 | SRV and autoconfig point to `mta`; SRV is missing `_submission` for 587 | Service hostnames default to the system hostname; Stalwart only publishes SRV for encrypted ports (`_submissions` for 465 is there; `_submission` for 587 is only published when the service is marked cleartext) | Set all Advertised Services to `mail.example.com`; uncheck `srv` and write the full SRV set in Cloudflare by hand |
| 9 | Changed service or MX settings but DNS didn't change | These changes aren't republished automatically | Run a DnsManagement task (updateRecords) by hand |
| 10 | ACME `dns.record-propagation-timeout` in the logs looks like a failure | It's only a WARN; after the timeout it still hands off to Let's Encrypt for validation | Wait for `acme.order-completed`; set Initial Propagation Delay to 30000 ms; don't restart in the middle |
| 11 | DnsManagement or AcmeRenewal tasks disappear after refreshing | Tasks are deleted automatically once they finish | Normal; trust the logs |
| 12 | Wildcard certificates fight with certificates elsewhere over `_acme-challenge.<domain>` | DNS-01 for wildcard and apex certificates both use this name (Stalwart with an empty SAN and the customer's web server both would) | Both acme.sh and Stalwart issue only the subdomains used, no wildcard, no apex |
| 13 | Opening `mta.example.com` in a browser gives ERR_SSL_UNRECOGNIZED_NAME_ALERT | nginx's default server refuses the handshake | By design; mta serves no web pages |
| 14 | Bulwark says "does not allow sign-ins from this website" | CORS isn't enabled, or is enabled but not yet applied | Enable Permissive CORS, then **restart** Stalwart |
| 15 | remoteIp in web login logs is always 127.0.0.1 | The log records the IP when the TCP connection is established (won't fix) | Verify with "ban a test IP + request with XFF returns 403", see [15.5](accounts-and-webmail.md#155-verify-the-client-ip-setting) |
| 16 | Testing with `/.well-known/jmap` returns 307 and there's no login in the log | That URL just redirects to `/jmap/session` | Request `/jmap/session` directly |
| 17 | Manually banned IP isn't blocked | Manual bans need Reload settings | Click Reload settings after adding |
| 18 | Gmail shows the ed25519 signature as `neutral (no key)` | Gmail doesn't support ed25519 | As long as the RSA one passes it's fine; keep both signatures |
| 19 | Direct delivery passes SPF/DKIM/DMARC with 10/10 on mail-tester, but lands in Gmail spam | New IP and new domain have no reputation | Use MXroute as the primary route; mark the message "Not spam" and reply to it; watch with Postmaster Tools |
| 20 | Use IPv4 and IPv6 together, or prefer one? | Reputation is built separately per address | Keep the default `ipv4_then_ipv6` so reputation concentrates on one IPv4 address |
| 21 | MXroute says Sender verify failed | The domain is treated as local in the MXroute panel | Set it to **Mail hosted elsewhere**; no catch-all needed |
| 22 | Want to use `relay@example.com` to send for other domains | An MXroute relay account can only use sender addresses on its own domain | One relay account and one route per domain, with rules split by `sender_domain` |
| 23 | restic says `unable to open cache` | No HOME when run by systemd | Add `RESTIC_CACHE_DIR=/var/cache/restic` to env |
| 24 | NAS pull fails with `/usr/bin/rrsync: not found` | The rsync package isn't installed on the server | `apt install rsync` (brings `/usr/bin/rrsync`) |
| 25 | `restic -r ./mta-restic` on the NAS says repository does not exist | You're already inside the repository directory | Use `restic -r .` |
| 26 | `After=` between the two timers doesn't prevent them running together | `After=` only matters when both jobs are queued at the same time | Wrap both services in `flock /run/srv-maint.lock` |
| 27 | acme.sh reports a Cloudflare permission error when issuing a customer domain's certificate | The customer domain is in a different Cloudflare account, or example's Zone ID was used | Export that account's `CF_Token` and the matching `CF_Zone_ID` before issuing; in Stalwart also create a separate DNS Server and ACME Provider for that account |
| 28 | The autoconfig, autodiscover and mta-sts CNAMEs Stalwart publishes point to `mta` | These always point to the Default hostname and don't follow service hostnames | Uncheck these record types and write CNAMEs to `mail` by hand in Cloudflare; maintain the `_mta-sts` id by hand too |
| 29 | Want per-domain service hostnames for customer domains | Stalwart v1 doesn't support per-domain settings (still not in 1.0.3) | Add customer domains' SRV by hand and serve static autoconfig/autodiscover XML from nginx; the server addresses on Bulwark's settings page also come from that XML, picked by nginx per address domain. See [18.5](multi-domain.md#185-nginx-static-autoconfig-and-sites) |
| 30 | System hostname never got changed | Skipped Section [3](installation.md#3-step-1-system-initialization-server-initsh) | `bash server-init.sh --only hostname --hostname mta.example.com -y` |
| 31 | Ran a command on the wrong machine (NAS vs server) | Both are Debian with similar prompts | Check whether the prompt says `root@mta` or `root@nas` before running |
| 32 | Logging in at `https://mail.client.com` in a browser fails with `Unable to continue. Client metadata documents are disabled` | Stalwart's web UI (admin, account self-service) only trusts the one hostname in `STALWART_PUBLIC_URL`, and that variable takes only one value | Always log in to the web UI at `https://mail.example.com` (customers too); IMAP/SMTP/JMAP on `mail.client.com` are unaffected. Don't change the public URL and don't enable client metadata documents |
| 33 | The unified signature Sieve script does nothing | Used the nonexistent variable `${env.from}` | Use `${envelope.from}` for the sender and `${env.authenticated_as}` for the logged-in account; in expressions use `sender_domain` and `authenticated_as` |
| 34 | A newly created system Sieve script has no effect | Active is unchecked by default for System scripts | Check Active, then Reload settings (no restart needed) |
| 35 | Spam reports full of `RBL_SPAMHAUS_BLOCKED`, `URIBL_BLOCKED`, `DNSWL_BLOCKED` (0 points) | Blocklists refuse queries from provider shared DNS or public DNS (returning `127.255.255.254` etc.), so blocklist checks aren't working | Local recursive Unbound, with Stalwart's DNS Resolver set to Custom pointing at `127.0.0.1:5335` (Sections [6.2](installation.md#62-local-dns-resolver-unbound-for-stalwart-only) and [9](installation.md#9-step-7-fixes-after-first-login-listeners-logging-public-url-local-dns-resolver)) |
| 36 | Outbound DANE silently stops working after switching to a custom DNS | Stalwart validates DNSSEC itself and requires at least one server over TCP/TLS; with UDP only it decides DNSSEC is unavailable, logging `cannot validate DNSSEC` | Add one UDP and one TCP entry under Custom; it only checks at startup and on Reload settings, so make docker start after Unbound |
| 37 | Debian's unbound package may change the whole system's DNS | With resolvconf/openresolv installed, `unbound-resolvconf` changes resolv.conf to 127.0.0.1 | `RESOLVCONF=false` + `systemctl mask unbound-resolvconf.service` |

---

[← Operations Cheat Sheet](operations.md) | [Contents](../README.md#guide-contents)
