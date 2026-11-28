# Self-Hosted Mail Server Guides

Step-by-step, copy-paste guides for running your own mail server on a small VPS, written from a real deployment and kept up to date.

## Guides

| Guide | Stack | Minimum VPS |
|---|---|---|
| [Self-hosted mail on a 1 GB VPS](stalwart-1gb-vps.md) | Debian 13, Stalwart, Bulwark webmail, nginx, Unbound, acme.sh, MXroute relay, restic | 1 vCore / 1 GB RAM / 30 GB SSD |

---

## Self-Hosted Mail on a 1 GB VPS

**[Read the full guide →](stalwart-1gb-vps.md)**

Written for the LowEnd crowd. The hard part of self-hosting mail is not installing it. It is **getting mail delivered, staying out of the spam folder, getting certificates and DNS right the first time, and knowing where to look when something breaks**. This guide uses a **netcup 1 vCore / 1 GB RAM / 30 GB SSD** VPS as the example. It starts from a fresh Debian 13 install and goes all the way to multi-domain hosting, a unified signature, anti-spam and off-site backups. Every step comes with copy-paste commands and configs, and every pitfall I hit during the real deployment is written down (Section 21; check there first when troubleshooting).

**Problems this solves:**
- Mail from a new IP lands in Gmail spam → relay through MXroute, with direct delivery from the server as fallback (Section 16)
- Port 25, PTR and HELO don't match → one consistent hostname for hostname, PTR and HELO (Sections 3, 4)
- SPF / DKIM / DMARC / MTA-STS / TLS-RPT / DANE all set up in one go, with DNS records published automatically by Stalwart (Sections 11–13)
- Certificates fighting each other (wildcards, `_acme-challenge` conflicts) → nginx and Stalwart each issue their own, only for the names actually used (Sections 7, 11)
- Phones, Thunderbird and Outlook configure themselves from just the address and password (autoconfig / autodiscover / SRV)
- Anti-spam blocklist lookups all refused (`_BLOCKED`) → local recursive resolver with Unbound (Section 6.2)
- Runs on 1 GB RAM: the whole stack uses about 600 MB in practice (with 2 GB swap)
- Hosting customer domains (`mail.<customer-domain>`), one signature across all domains, automatic backups to a NAS at home (Sections 18, 19)

**Conventions:** The main domain is `example.com` (server `mta.example.com`, clients and admin `mail.example.com`, webmail `webmail.example.com`), the customer domain is `client.com`, and the server IPs are `203.0.113.10` / `2001:db8::10`. Replace them with your own. Version numbers are kept as-is so you can judge how current things are.

### Tech Stack

| Component | Role | Why this one |
|---|---|---|
| **VPS**: netcup 1 vCore / 1 GB / 30 GB, Debian 13 | Runs everything | Cheap, you can set PTR yourself, outbound port 25 is available |
| **[linux-server-init](https://github.com/jd82k/linux-server-init)** | System initialization | One command for firewall (nftables, no conflict with Docker), key-only SSH, automatic updates, swap and BBR; safe to re-run |
| **[Stalwart](https://stalw.art) v1** (Docker, host network) | The mail server | All-in-one mail server written in Rust: SMTP, IMAP, POP3, JMAP, ManageSieve, anti-spam, DKIM/SPF/DMARC/ARC/DANE, ACME certificates, automatic DNS management and a web admin, all in one binary. The classic stack is Postfix + Dovecot + Rspamd + Redis + a database + an admin panel glued together (mailcow's official minimum is 6 GB RAM + 1 GB swap); Stalwart runs on a 1 GB VPS |
| **[Bulwark](https://bulwarkmail.org)** | Webmail | Modern UI, the browser talks JMAP directly to Stalwart, thin backend with a small memory footprint; supports per-domain branding |
| **nginx mainline** (nginx.org repo) | HTTPS reverse proxy | Serves the web admin, webmail, client autoconfig and MTA-STS; supports HTTP/3. Mail ports do not go through nginx |
| **acme.sh** + Cloudflare DNS-01 | Certificates for nginx | Only the names actually used, no wildcard, no fighting over `_acme-challenge` with certificates elsewhere |
| **Cloudflare DNS** (all DNS-only, grey cloud) | DNS hosting | The API lets Stalwart publish DKIM, SPF, DMARC and other records automatically |
| **[MXroute](https://mxroute.com)** | Outbound relay | A new IP has no reputation, so direct delivery tends to land in spam. Mail goes through MXroute first and is delivered directly only after two failed attempts |
| **Unbound** (on the host) | DNS resolver for Stalwart | Public resolvers and provider resolvers get refused by blocklists; a local recursive resolver makes anti-spam actually work and also supports DNSSEC/DANE |
| **restic** + NAS pull | Backups | Daily encrypted snapshots; the NAS at home pulls them with read-only access and keeps 30 daily copies, so you can recover even if the server is compromised and the local backup deleted |
| **Sieve system script** | Unified signature | Each domain's signature lives in a key-value store, one script serves all domains, and individual accounts can be excluded |

### Contents

- [1. Architecture Overview](stalwart-1gb-vps.md#1-architecture-overview)
- [2. Hostnames, Ports, Directories, Certificate Responsibilities](stalwart-1gb-vps.md#2-hostnames-ports-directories-certificate-responsibilities)
- [3. Step 1: System Initialization (server-init.sh)](stalwart-1gb-vps.md#3-step-1-system-initialization-server-initsh)
- [4. Step 2: DNS, PTR, Cloudflare Token](stalwart-1gb-vps.md#4-step-2-dns-ptr-cloudflare-token)
- [5. Step 3: nginx (nginx.org mainline) and Shared Config](stalwart-1gb-vps.md#5-step-3-nginx-nginxorg-mainline-and-shared-config)
- [6. Step 4: Docker and the Local DNS Resolver (Unbound)](stalwart-1gb-vps.md#6-step-4-docker-and-the-local-dns-resolver-unbound)
- [7. Step 5: acme.sh and nginx Certificates (DNS-01, Only the Names Used)](stalwart-1gb-vps.md#7-step-5-acmesh-and-nginx-certificates-dns-01-only-the-names-used)
- [8. Step 6: Deploying Stalwart (compose and Setup Wizard)](stalwart-1gb-vps.md#8-step-6-deploying-stalwart-compose-and-setup-wizard)
- [9. Step 7: Fixes After First Login (Listeners, Logging, Public URL, Local DNS Resolver)](stalwart-1gb-vps.md#9-step-7-fixes-after-first-login-listeners-logging-public-url-local-dns-resolver)
- [10. Step 8: Putting Stalwart Behind nginx](stalwart-1gb-vps.md#10-step-8-putting-stalwart-behind-nginx)
- [11. Step 9: Stalwart Automatic DNS, ACME Certificates, Service Hostnames](stalwart-1gb-vps.md#11-step-9-stalwart-automatic-dns-acme-certificates-service-hostnames)
- [12. Step 10: Manual DNS Records (example.com zone)](stalwart-1gb-vps.md#12-step-10-manual-dns-records-examplecom-zone)
- [13. Step 11: MTA-STS (enforce)](stalwart-1gb-vps.md#13-step-11-mta-sts-enforce)
- [14. Step 12: Accounts and Aliases](stalwart-1gb-vps.md#14-step-12-accounts-and-aliases)
- [15. Step 13: Bulwark Webmail](stalwart-1gb-vps.md#15-step-13-bulwark-webmail)
- [16. Step 14: MXroute Relay (Primary Route)](stalwart-1gb-vps.md#16-step-14-mxroute-relay-primary-route)
- [17. Step 15: Test Checklist](stalwart-1gb-vps.md#17-step-15-test-checklist)
- [18. Adding Customer Domains (the mail.<customer-domain> Model)](stalwart-1gb-vps.md#18-adding-customer-domains-the-mailcustomer-domain-model)
- [19. Step 16: Backups (restic + NAS) and Docker Auto-Updates](stalwart-1gb-vps.md#19-step-16-backups-restic--nas-and-docker-auto-updates)
- [20. Day-to-Day Operations Cheat Sheet](stalwart-1gb-vps.md#20-day-to-day-operations-cheat-sheet)
- [21. Pitfalls](stalwart-1gb-vps.md#21-pitfalls)
- [22. Summary](stalwart-1gb-vps.md#22-summary)

---

## License

[CC BY 4.0](LICENSE). You may share and adapt these guides, including commercially, as long as you give credit and link back to this repository.

## Contributing

Corrections and suggestions are welcome via issues or pull requests. Software changes quickly; if a step no longer matches the current version of Stalwart, Bulwark or another component, please open an issue with the version you're running.
