# The Most Complete Self-Hosted Mail Server Guide for a 1 GB VPS: Debian 13 + nginx (reverse proxy) + Unbound (DNS resolver) + acme.sh (HTTPS certificates) + Stalwart (mail server) + Bulwark (webmail) + MXroute (outbound relay) + restic (backups), with 37 Pitfalls Documented

## Before You Start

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

## Tech Stack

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

---

## Table of Contents

1. Architecture overview
2. Hostnames, ports, directories, certificate responsibilities
3. Step 1: System initialization (server-init.sh)
4. Step 2: DNS, PTR, Cloudflare token
5. Step 3: nginx (nginx.org mainline) and shared config
6. Step 4: Docker and the local DNS resolver (Unbound)
7. Step 5: acme.sh and nginx certificates (DNS-01, only the names used)
8. Step 6: Deploying Stalwart (compose and setup wizard)
9. Step 7: Fixes after first login (listeners, logging, public URL, local DNS resolver)
10. Step 8: Putting Stalwart behind nginx (mail.example.com.conf)
11. Step 9: Stalwart automatic DNS, ACME certificates, service hostnames
12. Step 10: Manual DNS records (SPF, DMARC, etc.)
13. Step 11: MTA-STS (enforce)
14. Step 12: Accounts and aliases
15. Step 13: Bulwark webmail
16. Step 14: MXroute relay (primary route)
17. Step 15: Test checklist
18. Adding customer domains (the mail.<customer-domain> model)
19. Step 16: Backups (restic + NAS) and Docker auto-updates
20. Day-to-day operations cheat sheet
21. Pitfalls
22. Summary

---

## 1. Architecture Overview

```text
                     +---------------- VPS: mta.example.com ---------------+
  Internet           |                                                     |
  25 465 587 ------> |  Stalwart (Docker, host network)                    |
  993 995 4190 ----> |    mail ports: 25 465 587 993 995 4190              |
                     |    HTTP: 127.0.0.1:8080 only                        |
                     |                                                     |
  80/443 TCP ------> |  nginx                                              |
  443 UDP (QUIC) --> |    mail.example.com, autoconfig, mta-sts --> :8080  |
                     |    webmail.example.com -------------------> :3000   |
                     |                                                     |
                     |  Bulwark (Docker, 127.0.0.1:3000)                   |
                     |  Unbound (host, 127.0.0.1:5335, DNS for Stalwart)   |
                     +-----------------------------------------------------+
```

- **Outbound**: mail from example.com tries MXroute (`relay@example.com`, port 465) for the first two attempts, and is delivered directly from the server if both fail.
- **Stalwart** handles every mail protocol: inbound SMTP, submission, IMAP, JMAP, Sieve, anti-spam, DKIM, plus its own web admin.
- **nginx** only handles HTTP(S): it proxies Stalwart's admin and JMAP, Bulwark, client autoconfig and MTA-STS. Mail ports do not go through nginx.
- **Unbound** is a local recursive DNS resolver used only by Stalwart (blocklist lookups, DNSSEC/DANE). Everything else on the host keeps using the provider's DNS. See Section 6.2.
- **Bulwark** is a frontend with a very thin backend: the browser connects to `mail.example.com` over JMAP directly, and mail data never passes through Bulwark.
- **Two sets of certificates**:
  - nginx uses certificates issued by acme.sh via DNS-01, listing only the names used, **no wildcard**.
  - Stalwart's IMAP/SMTP uses certificates it issues itself via ACME DNS-01.
  - Neither touches `_acme-challenge.<domain>` (the apex), so they never interfere with this domain's certificates on other servers (for example the website's `www`).

---

## 2. Hostnames, Ports, Directories, Certificate Responsibilities

### Hostnames

| Name | Purpose | DNS | Certificate from |
|---|---|---|---|
| `mta.example.com` | MX, PTR, HELO, system hostname, mx in MTA-STS | A/AAAA, grey cloud | Stalwart ACME (SAN: mta, mail) |
| `mail.example.com` | Client IMAP/SMTP, web admin, JMAP, OAuth public URL | A/AAAA, grey cloud | Stalwart ACME for IMAP/SMTP; acme.sh for HTTPS |
| `webmail.example.com` | Bulwark | CNAME → `mail.example.com`, grey cloud | acme.sh |
| `autoconfig` / `autodiscover` / `mta-sts` `.example.com` | Client autoconfig, MTA-STS | **Manual** CNAME → `mail.example.com`, grey cloud | acme.sh |

**Rule**: `mta` is only for MX, PTR and HELO (server-to-server traffic). Every user-facing or HTTP name is a CNAME to `mail`.

In Stalwart v1, the autoconfig, autodiscover and mta-sts CNAMEs it publishes automatically always point to the Default hostname (`mta`), and there is no option to change that. So we don't let it publish these records and maintain them by hand instead.

- Public IPv4: `203.0.113.10`
- Public IPv6: `2001:db8::10`

### Ports

| Port | Protocol | Service | Public |
|---|---|---|---|
| SSH | TCP | sshd | Managed by server-init |
| 80 | TCP | nginx | ✅ |
| 443 | TCP + **UDP** | nginx (HTTP/2, HTTP/3) | ✅ |
| 25 | TCP | Stalwart SMTP inbound | ✅ |
| 465 | TCP | Stalwart Submissions (implicit TLS) | ✅ |
| 587 | TCP | Stalwart Submission (STARTTLS, **must be created manually**) | ✅ |
| 993 | TCP | Stalwart IMAPS | ✅ |
| 995 | TCP | Stalwart POP3S (implicit TLS) | ✅ |
| 4190 | TCP | Stalwart ManageSieve | ✅ |
| 8080 | TCP | Stalwart HTTP | ❌ bound to 127.0.0.1 only |
| 3000 | TCP | Bulwark | ❌ bound to 127.0.0.1 only |
| 5335 | UDP + TCP | Unbound (Stalwart's DNS resolver) | ❌ bound to 127.0.0.1 only |
| 110/143 | | Plaintext POP3/IMAP | ❌ not opened |

### Directories

```text
/srv/stalwart/   compose.yaml, etc/ (config.json), data/ (RocksDB)
/srv/bulwark/    compose.yaml, .env, data/
/etc/nginx/      conf.d/, snippets/, ssl/<domain>/
/var/www/acme    acme.sh webroot (spare; all certificates use DNS-01)
/etc/restic/     env, password (backups)
/etc/unbound/unbound.conf.d/stalwart.conf   Unbound config (Section 6.2)
/var/backups/restic   local backup repository (pulled daily by the NAS)
```

Everything on the server lives under `/srv/<app>`, with the compose file and data in the same directory.

---

## 3. Step 1: System Initialization (server-init.sh)

Harden the fresh Debian install first with [linux-server-init](https://github.com/jd82k/linux-server-init). It is an open-source Bash script supporting Debian 12/13 and Ubuntu 22.04/24.04/26.04. It is safe to re-run and leaves anything already compliant untouched.

Its modules (in execution order):

| Module | What it does |
|---|---|
| `swap` | Creates `/swapfile` sized to RAM if there is no swap (a 1 GB VPS really needs it); existing swap is left alone |
| `time` | Timezone (UTC by default) + chrony with NTS-authenticated time sync |
| `locale` | System locale (`en_US.UTF-8` by default) |
| `hostname` | Hostname and `/etc/hosts` (only runs when `--hostname` is given) |
| `firewall` | nftables firewall: inbound denied by default, only the ports you list are open; does not interfere with Docker's rules |
| `ssh` | Key-only login, root by key only; rolls back automatically if the change breaks SSH |
| `users` | ⚠️ **Deletes every regular user except root, including home directories** (meant for fresh servers) |
| `autoupdate` | unattended-upgrades + needrestart to restart affected services automatically |
| `docker` | Turns Docker live-restore on, off, or leaves it alone (Docker isn't installed yet, so this is skipped) |
| `bbr` | BBR congestion control and network buffers |
| `update` | Upgrades all packages |

### 3.1 Preparation: Make Sure root Can Log In with a Key

The script switches SSH to key-only login, so **root must already have a working public key**. Otherwise it refuses to run the ssh and users modules (so you can't lock yourself out).

```bash
# On your own computer (run ssh-keygen -t ed25519 first if you have no key)
ssh-copy-id root@203.0.113.10
ssh root@203.0.113.10          # confirm you can log in without a password
```

If the VPS doesn't allow root password login, add the public key to root in the provider's panel, or pass it to the script with `--root-key 'ssh-ed25519 AAAA...'`.

### 3.2 Download and Dry Run

```bash
# Everything below runs on the server as root
curl -fsSLO https://raw.githubusercontent.com/jd82k/linux-server-init/main/server-init.sh
less server-init.sh          # worth reading first
bash server-init.sh --check  # check only, changes nothing, lists what each module would change
```

### 3.3 Initialize with One Command

```bash
bash server-init.sh --all \
  --hostname mta.example.com \
  --tcp-ports 80,443,25,465,587,993,995,4190 \
  --udp-ports 443 \
  --auto-update all \
  -y
```

Parameters:
- `--all`: run all default modules. If the server **has other regular users you want to keep**, add `--skip users`.
- `--hostname mta.example.com`: the hostname must match the future PTR (reverse DNS) and SMTP HELO, all `mta.example.com`.
- `--tcp-ports`: public TCP ports. Stalwart uses host networking, so its ports go through the firewall's input chain and the mail ports must be listed here:

  | Port | Purpose |
  |---|---|
  | 80, 443 | nginx (web admin, webmail, certificates, autoconfig, MTA-STS) |
  | 25 | Inbound mail (server to server) |
  | 465, 587 | Client sending (SMTP submission) |
  | 993 | IMAPS |
  | 995 | POP3S (drop it if you don't need POP3) |
  | 4190 | ManageSieve (clients managing filter rules) |

  Not needed: 8080 (Stalwart admin, bound to 127.0.0.1, proxied by nginx), 3000 (Bulwark, bound to 127.0.0.1), 5335 (Unbound from Section 6.2, bound to 127.0.0.1). The script allows the SSH port automatically.
- `--udp-ports 443`: HTTP/3 (QUIC).
- `--auto-update all`: automatic updates from every APT source (including the Docker and nginx.org repos added later). Use `security` if you only want security updates.
- `-y`: don't ask for confirmation. Drop `-y` if you want to see the plan first and confirm before it continues.
- Timezone stays at the default UTC (consistent log timestamps, recommended on servers), and swap uses the default automatic size.

Optional parameters:
- `--ssh-port 2222`: change the SSH port. Do it in two runs: first run with this parameter (old and new ports both open), log in on the new port, then run `bash server-init.sh --only ssh,firewall --close-old-ssh-port -y` to close the old one. Remember to allow the new port in your provider's security group too.
- `--ssh-allow-from YOUR_IP/32`: only allow SSH from that IP. Skip it if your home IP changes.
- `--auto-reboot 04:00`: reboot automatically at this time when an update requires it (no automatic reboot by default).
- If you don't want to remember parameters, just run `bash server-init.sh` for an interactive menu.

### 3.4 Check the Result

```bash
hostnamectl | grep -i hostname                   # mta.example.com
nft list ruleset | grep dport                    # the ports listed above
swapon --show; free -m                           # /swapfile present (about 2 GB swap for 1 GB RAM)
timedatectl | grep -iE 'time zone|synchronized'  # Time zone: Etc/UTC, System clock synchronized: yes
systemctl is-enabled unattended-upgrades         # enabled
sysctl net.ipv4.tcp_congestion_control           # bbr
cat /etc/server-init.conf                        # saved settings, reused as defaults next run
tail -20 /var/log/server-init.log                # log; changed files are backed up in /var/backups/server-init/
```

Open a second terminal and log in with your key once to confirm SSH works before closing the current session.

### 3.5 Changing Ports Later

Settings are saved in `/etc/server-init.conf`. To add a port later, **write out the complete port list again** (the firewall is regenerated from the list every time):

```bash
bash server-init.sh --only firewall --tcp-ports 80,443,25,465,587,993,995,4190 --udp-ports 443 -y
```

### 3.6 Outbound Port 25 and IP Reputation

```bash
ip -4 addr show scope global; ip -6 addr show scope global
apt-get install -y netcat-openbsd dnsutils
nc -4 -vz -w5 gmail-smtp-in.l.google.com 25        # outbound 25 must work (for direct delivery)
nc -6 -vz -w5 gmail-smtp-in.l.google.com 25
```

Many VPS providers block outbound port 25 by default; if it fails, ask your provider to unblock it. Check both IPs against the [MXToolbox blacklist check](https://mxtoolbox.com/blacklists.aspx).

---

## 4. Step 2: DNS, PTR, Cloudflare Token

1. **Cloudflare (example.com zone)**: only the two names `mta` and `mail` get A and AAAA records; `webmail` is a CNAME → `mail.example.com`. **Everything grey cloud (DNS only).**
   - Rule: only these two names carry IPs. If the IP ever changes, you edit just these two; everything else is a CNAME.
2. **netcup SCP → Server → Network → rDNS**: set both IPv4 and IPv6 to `mta.example.com`.
3. **Cloudflare → My Profile → API Tokens**, create a token from the "Edit zone DNS" template, with Zone Resources set to example.com plus any customer domains you add later. Both acme.sh and Stalwart use it. Each time you add a customer domain, add that zone to this token.
4. Note down the Zone ID of example.com.

Verify:
```bash
dig +short A mta.example.com     # 203.0.113.10
dig +short AAAA mta.example.com  # 2001:db8::10
dig +short -x 203.0.113.10       # mta.example.com.
dig +short -x 2001:db8::10       # mta.example.com.
```

---

## 5. Step 3: nginx (nginx.org mainline) and Shared Config

```bash
apt-get install -y curl gnupg2 ca-certificates debian-archive-keyring
curl -fsSL https://nginx.org/keys/nginx_signing.key | gpg --dearmor -o /usr/share/keyrings/nginx-archive-keyring.gpg
cat > /etc/apt/sources.list.d/nginx.sources <<'EOF'
Types: deb
URIs: https://nginx.org/packages/mainline/debian
Suites: trixie
Components: nginx
Signed-By: /usr/share/keyrings/nginx-archive-keyring.gpg
EOF
cat > /etc/apt/preferences.d/99nginx <<'EOF'
Package: *
Pin: origin nginx.org
Pin: release o=nginx
Pin-Priority: 900
EOF
apt-get update && apt-get install -y nginx && nginx -v    # needs ≥ 1.29.7 (I got 1.31.x)

mkdir -p /var/www/acme /etc/nginx/ssl /etc/nginx/snippets
mv /etc/nginx/conf.d/default.conf /root/nginx-default.conf.bak
```

### `/etc/nginx/conf.d/00-common.conf` (http level, inherited by every site)

```nginx
# Server-wide (http level) shared settings. Only settings that are the same for every site and differ from nginx defaults.
# No response headers here: each site needs different ones, so they go in each site's 443 server (snippets/https-headers.conf).
# ssl_protocols (TLSv1.2 TLSv1.3) and ssl_prefer_server_ciphers off are already the defaults, so they're omitted.

ssl_session_cache shared:SSL:10m;
ssl_session_timeout 1d;
ssl_certificate_compression on;
server_tokens off;

# No need for "http2 on" in each site; HTTP/3 is enabled per site with listen ... quic
http2 on;
quic_gso on;

# WebSocket (used by snippets/proxy.conf)
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
```

### `/etc/nginx/conf.d/default-server.conf`

```nginx
# Requests by IP or unknown hostname: drop HTTP, refuse the TLS handshake on HTTPS (don't expose certificates)
# reuseport can only appear once per address:port, so it's only here
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    return 444;
}
server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    listen 443 quic default_server reuseport;
    listen [::]:443 quic default_server reuseport;
    server_name _;
    ssl_reject_handshake on;
}
```

### `/etc/nginx/snippets/acme.conf`

```nginx
# acme.sh webroot validation. Include it in both the 80 and 443 servers:
# with orange cloud + Cloudflare "Always Use HTTPS", the validation request is redirected to https and reaches the origin on 443
location ^~ /.well-known/acme-challenge/ { root /var/www/acme; }
```

### `/etc/nginx/snippets/acme-redirect.conf`

```nginx
# Generic port 80: acme validation + redirect everything else to https
include snippets/acme.conf;
location / { return 301 https://$host$request_uri; }
```

### `/etc/nginx/snippets/proxy.conf`

```nginx
# proxy_set_header does not merge: wherever this file is included, don't add any other proxy_set_header
# X-Forwarded-For is overwritten with $remote_addr (not appended), so clients can't spoof it; Stalwart's forwardedHops=1 relies on this
proxy_set_header Host              $host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-For   $remote_addr;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header Upgrade           $http_upgrade;
proxy_set_header Connection        $connection_upgrade;
```

### `/etc/nginx/snippets/https-headers.conf`

```nginx
# Include once in every 443 server. Only the two headers that relate to HTTPS itself and that backends won't send:
#   Alt-Svc: tells browsers HTTP/3 is available
#   HSTS: use HTTPS only from now on
# X-Content-Type-Options, Referrer-Policy, X-Frame-Options, CSP etc. are up to each site
# (WordPress, Stalwart and Bulwark already send some of them; adding them in nginx would duplicate them).
# Note: once a location has its own add_header, it stops inheriting these two, so include this file again in that location.
add_header Alt-Svc 'h3=":443"; ma=86400' always;
add_header Strict-Transport-Security "max-age=31536000" always;
```

```bash
nginx -t && systemctl enable --now nginx && systemctl reload nginx
ss -lntup | grep nginx     # TCP 80/443 and UDP 443, on both v4 and v6
```

**Rules**:
- Write redirects as a location-level `location / { return 301 ...; }`. **Don't use a server-level `return`**, or the acme location gets skipped.
- Every site's 80 server includes `acme-redirect.conf`; every 443 server includes `acme.conf` and `https-headers.conf`.
- Response headers are never set at the http level (00-common.conf), only inside each site's own server, so they don't affect other sites.

---

## 6. Step 4: Docker and the Local DNS Resolver (Unbound)

### 6.1 Docker

```bash
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
cat > /etc/apt/sources.list.d/docker.sources <<'EOF'
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: trixie
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
EOF
apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "local",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
EOF
systemctl restart docker && docker info | grep -iE 'live restore|logging driver'
# Should show Live Restore Enabled: false, Logging Driver: local
```

**Docker live-restore stays off.** live-restore keeps containers running while Docker restarts or gets a patch release (e.g. 29.9.0 → 29.9.1), but it does not support minor or major upgrades (e.g. 29.9 → 29.10): after such an upgrade, still-running containers may no longer be managed by Docker and have to be stopped and started by hand. Section 3 set `--auto-update all`, so Docker gets upgraded to new minor versions automatically, which is why it stays off. With it off, an upgrade stops the containers first and brings them back according to their restart policy; every compose file in this guide has `restart: unless-stopped`. If you enabled it before, turn it off with `bash server-init.sh --only docker --live-restore no -y` (reload only, containers aren't restarted).

### 6.2 Local DNS Resolver: Unbound (for Stalwart Only)

**Why**: Stalwart's anti-spam queries blocklists such as Spamhaus, URIBL and DNSWL. Blocklist operators rate-limit by query source, and **queries through public resolvers (8.8.8.8, 1.1.1.1, etc.) or a VPS provider's shared resolvers are refused**, returning codes like `127.255.255.254`. When that happens, the spam report shows tags ending in `_BLOCKED` such as `RBL_SPAMHAUS_BLOCKED`, `URIBL_BLOCKED` and `DNSWL_BLOCKED` (scored 0), which means none of the blocklist checks are working. Stalwart's official recommendation is to run a local recursive resolver that asks each blocklist's authoritative servers directly. References: [Stalwart DNSBL](https://stalw.art/docs/spamfilter/dnsbl/), [Stalwart DNS resolver](https://stalw.art/docs/server/dns/resolver/).

**Design**:
- Unbound is installed on the host from the official Debian package. There is no official Unbound Docker image and third-party images lag behind; the Debian package is maintained by the security team and is covered by the automatic updates from Section 3.
- It listens only on `127.0.0.1:5335` and leaves the host's `/etc/resolv.conf` alone, so everything else on the host keeps using the provider's DNS. Only Stalwart points to it, in its admin (set at first login in Section 9).
- Stalwart uses host networking, so 127.0.0.1 inside the container is the host.

**Pitfalls to avoid**:
| Pitfall | Fix |
|---|---|
| The Debian package's `unbound-resolvconf` switches the whole system's DNS to 127.0.0.1 if resolvconf/openresolv is installed | Set `RESOLVCONF=false` and mask that service |
| Stalwart validates DNSSEC itself and requires at least one DNS server over TCP or TLS; otherwise it decides DNSSEC is unavailable and **silently disables outbound DANE** | Add one UDP and one TCP entry in Stalwart (Section 9) |
| Stalwart only checks DNSSEC at startup and on Reload settings. If Docker starts before Unbound at boot, the check fails and DANE stays off until the next reload or restart | Make docker.service start after Unbound |
| ACME (DNS-01) checks through the resolver whether the TXT record is live; "not found" gets cached (up to 1 hour by default in Unbound) and renewal times out | `cache-max-negative-ttl: 60` |
| Many Unbound tutorials enable `serve-expired` and set `cache-min-ttl`, which makes blocklist lookups use stale results | Enable neither |
| Only 1 GB of RAM | 1 thread, 8 MB / 16 MB cache, about 30 MB actual usage |

The firewall from Section 3 already allows loopback and return traffic, and outbound is open, so Unbound needs no firewall changes.

**Check first**:
```bash
ss -lntup | grep -E ':53 |:5335 '                       # should print nothing (ports free)
ls -l /etc/resolv.conf; cat /etc/resolv.conf            # note the current DNS; it should stay the same afterwards
dpkg -l resolvconf openresolv 2>/dev/null | grep ^ii    # fine if installed; its hook is disabled below
apt-cache policy unbound | head -3                      # should be 1.26.x on Debian 13
```

**Install and configure**:
```bash
# 1. Put the config in place first (the package starts with it right away on install)
mkdir -p /etc/unbound/unbound.conf.d
cat > /etc/unbound/unbound.conf.d/stalwart.conf <<'CONF'
# Local recursive resolver, for Stalwart only
server:
    interface: 127.0.0.1@5335
    access-control: 127.0.0.0/8 allow
    do-ip4: yes
    do-ip6: yes
    do-udp: yes
    do-tcp: yes
    num-threads: 1
    msg-cache-size: 8m
    rrset-cache-size: 16m
    # ACME TXT checks and blocklists both need fresh answers: cache "not found" for at most 60 seconds
    cache-max-negative-ttl: 60
    prefetch: yes
    hide-identity: yes
    hide-version: yes
    verbosity: 1
    # serve-expired and cache-min-ttl intentionally left off
CONF

# 2. Install
apt-get update && apt-get install -y unbound

# 3. Stop it from changing the host's DNS
grep -q '^RESOLVCONF=' /etc/default/unbound && sed -i 's/^RESOLVCONF=.*/RESOLVCONF=false/' /etc/default/unbound || echo 'RESOLVCONF=false' >> /etc/default/unbound
systemctl mask --now unbound-resolvconf.service

# 4. Boot order: Docker waits for Unbound (Wants, not Requires, so a failed Unbound won't hold Docker back)
mkdir -p /etc/systemd/system/docker.service.d
printf '[Unit]\nWants=unbound.service\nAfter=unbound.service\n' > /etc/systemd/system/docker.service.d/after-unbound.conf
systemctl daemon-reload

# 5. Check the config and restart
unbound-checkconf && systemctl restart unbound && systemctl is-active unbound
```

**Verify**:
```bash
ss -lntup | grep -E ':53 |:5335 '                             # only udp and tcp on 127.0.0.1:5335, nothing on :53
cat /etc/resolv.conf                                          # same as before the install
dig +short 2.0.0.127.zen.spamhaus.org                         # baseline via provider DNS: most likely 127.255.255.254 (refused)
dig @127.0.0.1 -p 5335 +short 2.0.0.127.zen.spamhaus.org      # 127.0.0.2 / 127.0.0.4 / 127.0.0.10 (test entries)
dig @127.0.0.1 -p 5335 +short test.uribl.com.multi.uribl.com  # 127.0.0.14
dig @127.0.0.1 -p 5335 +short 2.0.0.127.list.dnswl.org        # 127.0.10.0
dig @127.0.0.1 -p 5335 +tcp +dnssec isc.org SOA | grep flags  # ad flag present (validated), and TCP works
dig @127.0.0.1 -p 5335 dnssec-failed.org | grep status        # SERVFAIL (badly signed domain refused, so validation works)
systemctl is-enabled unbound-resolvconf.service unbound       # masked, enabled
free -m                                                       # memory barely changes
```

Stalwart isn't deployed yet. Its side of this is done together with the other settings at first login in Section 9, so it uses Unbound from the start.

**Related files** (already covered by the backups in Section 19):
- `/etc/unbound/unbound.conf.d/stalwart.conf`: the config above
- `/etc/default/unbound`: `RESOLVCONF=false`
- `/etc/systemd/system/docker.service.d/after-unbound.conf`: boot order

**Troubleshooting**:
```bash
systemctl status unbound --no-pager
journalctl -u unbound --since -1h --no-pager | tail
dig @127.0.0.1 -p 5335 +short 2.0.0.127.zen.spamhaus.org                             # should return 127.0.0.2 etc.
unbound-control stats_noreset | grep -E 'total.num.queries|total.num.cachehits|mem'  # query volume and cache hits
```
- If Unbound is down, every DNS lookup in Stalwart fails: outbound mail queues and retries, and inbound SPF/DKIM checks fail. Run `systemctl restart unbound`; if you can't fix it quickly, switch Stalwart's DNS Resolver back to System for now.
- Unbound is updated automatically by Debian and restarts for a few seconds during an update; Stalwart retries failed lookups automatically.
- Both IPv4 and IPv6 are used to query blocklist servers (picked by response time). Both addresses are yours, so that's fine. Add `prefer-ip4: yes` if you want IPv4 only.
- Each blocklist's free tier is roughly 100,000 queries per day (Spamhaus doesn't publish a number; it requires non-commercial, low volume). A small mail server won't come close.

---

## 7. Step 5: acme.sh and nginx Certificates (DNS-01, Only the Names Used)

```bash
curl https://get.acme.sh | sh -s email=<your-email>
~/.acme.sh/acme.sh --set-default-ca --server letsencrypt

export CF_Token='<Cloudflare token>'
export CF_Zone_ID='<Zone ID of example.com>'
~/.acme.sh/acme.sh --issue --dns dns_cf \
  -d mail.example.com -d webmail.example.com \
  -d autoconfig.example.com -d autodiscover.example.com -d mta-sts.example.com

mkdir -p /etc/nginx/ssl/mail.example.com
~/.acme.sh/acme.sh --install-cert -d mail.example.com --ecc \
  --key-file       /etc/nginx/ssl/mail.example.com/key.pem \
  --fullchain-file /etc/nginx/ssl/mail.example.com/fullchain.pem \
  --reloadcmd 'systemctl reload nginx'

# Check the installed cert: subject is mail.example.com, all 5 names in the SAN, notAfter about 90 days out
openssl x509 -in /etc/nginx/ssl/mail.example.com/fullchain.pem -noout -subject -ext subjectAltName -enddate
```

- The token is saved and used for automatic renewals.
- acme.sh names the certificate after the **first `-d`** (directory `~/.acme.sh/mail.example.com_ecc/`), so later `--install-cert`, `--renew` and `--remove` all use `-d mail.example.com`.
- To add a new web name later, rerun `--issue ... --force` with the full `-d` list (old plus new). No need to rerun `--install-cert`.
- Naming: the mail site file is `mail.<domain>.conf` and the certificate directory is `/etc/nginx/ssl/mail.<domain>/` (matching the certificate's first name). That leaves `<domain>.conf` and `ssl/<domain>/` free for the domain's website if you ever host it on the same machine.
- Stalwart's certificate SAN is `mta`, `mail` (see Section 11), so both sides use `_acme-challenge.mail.example.com`. Each side only adds and removes its own TXT values and their renewal times differ, so normally there is no conflict.

---

## 8. Step 6: Deploying Stalwart (compose and Setup Wizard)

### `/srv/stalwart/compose.yaml`

```yaml
services:
  stalwart:
    image: stalwartlabs/stalwart:v1  # the v1 tag only upgrades within 1.x
    container_name: stalwart
    init: true
    restart: unless-stopped
    network_mode: host               # sees clients' real IPv4/IPv6; ports are controlled by the host firewall
    environment:
      # In setup / recovery mode, bind 8080 to localhost only
      STALWART_RECOVERY_MODE_BIND: 127.0.0.1
      # The default healthcheck probes 127.0.0.1:443, which is nginx under host networking, so probe 8080 instead
      STALWART_HEALTHCHECK_URL: http://127.0.0.1:8080/healthz/live
      # Public URL for admin, OAuth and JMAP. If unset it defaults to the hostname mta.example.com and login fails with Unknown client id
      STALWART_PUBLIC_URL: https://mail.example.com
    volumes:
      - ./etc:/etc/stalwart
      - ./data:/var/lib/stalwart
```

```bash
mkdir -p /srv/stalwart/etc /srv/stalwart/data
cd /srv/stalwart && docker compose pull
docker run --rm --entrypoint id stalwartlabs/stalwart:v1  # if it's not root, chown the dirs to its uid:gid
docker compose up -d
docker logs stalwart 2>&1 | grep -A8 'bootstrap mode'     # temporary admin password
```

Open a tunnel from your own computer: `ssh -L 8080:127.0.0.1:8080 root@203.0.113.10`, then open `http://127.0.0.1:8080/admin`.

### Filling In the Wizard

| Page | Setting |
|---|---|
| Basics | Hostname **`mta.example.com`**, default domain **`example.com`** |
| Automatically Obtain TLS Certificate | **Off** (it uses TLS-ALPN-01, which needs exclusive use of 443 and conflicts with nginx) |
| Generate Email Signing Keys | **On** (generates DKIM) |
| Storage | RocksDB, path `/var/lib/stalwart/`, Min blob 4 KB; **Write buffer 32 MB**; **Block cache 64 MB**; everything else Use data store / Local in-process |
| Account Directory | Use the internal directory |
| Logging | **Console**; ANSI colors off; Multiline off; Level Info; Lossy off; **Buffered writes off** |
| Automatic DNS Management | **Manual** (if you pick Cloudflare in the wizard, it immediately publishes `spf mx -all` and `p=reject`; enable it in the admin after setup instead) |

The **`admin@example.com` password on the final screen is shown only once. Save it to your password manager right away.**

⚠️ **Stalwart does not restart itself after saving**; refreshing the page still shows the wizard. **Save only once**, then restart (next step). Saving twice creates two Console tracers.

---

## 9. Step 7: Fixes After First Login (Listeners, Logging, Public URL, Local DNS Resolver)

On the first start after the wizard, Stalwart listens on 443 and conflicts with nginx. So stop nginx first:

```bash
systemctl stop nginx
cd /srv/stalwart && docker compose restart stalwart
docker logs --tail 30 stalwart       # bootstrap mode should no longer appear
```

At this point, logging in via `http://127.0.0.1:8080` fails with **Unknown client id** (the OAuth callback URL doesn't match). While nginx is stopped, open **`https://mta.example.com/admin`** directly: the browser warns about a self-signed certificate, click through, and log in as `admin@example.com`.

Do all of the following in the admin in one go:

1. **Logging**: if Telemetry / Tracers has two Console tracers, delete one, then click **Reload settings** (otherwise the anti-spam rules don't activate).
2. **Settings → Network → Listeners**:
   - Delete `https` (443)
   - Change the Bind of `http` to **`127.0.0.1:8080`**
   - Create `submission`: Bind `[::]:587`, Protocol SMTP, Use TLS **on**, Implicit TLS **off** (i.e. STARTTLS)
3. **Settings → Network → DNS → DNS Resolver**: use the Unbound installed in Section 6.2 (the default System uses the provider's DNS, and blocklist lookups get refused).
   - Type: **Custom**
   - Add two Servers: `127.0.0.1` port `5335` protocol **UDP**; `127.0.0.1` port `5335` protocol **TCP**. Double-check the protocol of each, and **don't pick TLS** (local Unbound doesn't offer it). **The TCP entry is mandatory**, otherwise Stalwart decides DNSSEC is unavailable and disables DANE.
   - Leave the rest at defaults:

     | Field | Value | Notes |
     |---|---|---|
     | Max Attempts | 2 | Retries on failure |
     | Concurrent Requests | 2 | Both entries are the same address; Stalwart merges them into one server by IP (with UDP and TCP connections), so queries aren't duplicated |
     | Timeout | 5 seconds | |
     | Enable EDNS | On | **Must be on**, DNSSEC needs it |
     | Preserve Intermediates | On | Doesn't affect results |
     | Try TCP on Error | On | Falls back to TCP if UDP fails |
4. Save.

Then:
```bash
cd /srv/stalwart && docker compose up -d && docker compose restart stalwart   # listener changes need a restart
ss -lntp | grep -E ':(25|465|587|993|995|4190|8080|443)\b'
# Expected: 443 is not stalwart; 8080 only on 127.0.0.1; 25/465/587/993/995/4190 all present
docker logs --since 5m stalwart 2>&1 | grep -i 'cannot validate DNSSEC'   # should print nothing
systemctl start nginx
```

If the DNSSEC grep prints something (`The configured DNS resolver cannot validate DNSSEC. DANE has been disabled to avoid deferring mail.`), the DNS Resolver isn't set up right: check that the TCP entry exists and EDNS is on, fix it, then Reload settings. Whether the blocklists work can be checked once mail is flowing, in the tests in Section 17 (`X-Spam-Result` should contain no `_BLOCKED`).

### 9.1 Automatic Banning: Set Ban Durations

**Settings › Security › Settings → Automatic IP Banning**. Keep the default Rate and only fill in Duration (in milliseconds). Duration is empty by default, **which means a permanent ban**: a customer's phone retrying a wrong password could get the whole office IP banned forever.

| Item | Rate (default, unchanged) | Duration |
|---|---|---|
| Authentication failure ban | 100 / 1 day | `86400000` (1 day) |
| Abuse attempt ban | 35 / 1 day | `604800000` (7 days) |
| Loitering ban | 150 / 1 day | `86400000` (1 day) |
| Port scanning ban | 30 / 1 day | `2592000000` (30 days) |

- Keep the default HTTP banned paths (`*.php*`, `*/wp-*` etc. are banned immediately). Stalwart only receives requests for mail.* and other mail-related names; requests for websites on the same machine (e.g. WordPress) never reach Stalwart, so they can't trigger false bans.
- **Settings › Security › Allowed IPs**: add your home static public IP (skip if it changes).
- Click **Reload settings** when done. IPs that were already banned permanently have to be removed by hand under **Blocked IPs**.

Reference: [Auto-ban](https://stalw.art/docs/server/auto-ban/)

### 9.2 Data Retention

**Settings › Storage › Data Retention**:
- Auto-Expunge: Trash and Junk are purged after 30 days by default; keep that.
- Telemetry: set a short retention for logs and metrics (e.g. 7 days) to save disk (only 30 GB).
- Recovering deleted mail (Archiving) is an Enterprise feature, not available in the free edition.

Reference: [Mail retention](https://stalw.art/docs/email/settings/maintenance/)

---

## 10. Step 8: Putting Stalwart Behind nginx

### `/etc/nginx/conf.d/mail.example.com.conf`

```nginx
# mail.example.com → Stalwart (web admin, JMAP, OAuth, self-service portal)
# autoconfig / autodiscover / mta-sts .example.com → Stalwart
# webmail.example.com's 443 server is in webmail.example.com.conf
# mta.example.com serves no web pages; default-server refuses the handshake (ERR_SSL_UNRECOGNIZED_NAME_ALERT in the browser is expected)
server {
    listen 80;
    listen [::]:80;
    server_name mail.example.com webmail.example.com
                autoconfig.example.com autodiscover.example.com mta-sts.example.com;
    include snippets/acme-redirect.conf;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    listen 443 quic;
    listen [::]:443 quic;
    server_name mail.example.com
                autoconfig.example.com autodiscover.example.com mta-sts.example.com;
    ssl_certificate     /etc/nginx/ssl/mail.example.com/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/mail.example.com/key.pem;
    include snippets/https-headers.conf;
    include snippets/acme.conf;

    client_max_body_size 64m;  # JMAP attachment uploads
    include snippets/proxy.conf;
    proxy_buffering off;       # JMAP push (EventSource) is a long-lived connection, no buffering
    proxy_read_timeout 1h;
    proxy_send_timeout 1h;

    location / { proxy_pass http://127.0.0.1:8080; }
}
```

```bash
nginx -t && systemctl reload nginx
curl -s https://mail.example.com/.well-known/openid-configuration | head -c 300   # every URL in it should be https://mail.example.com
```

From now on, log in via **`https://mail.example.com/admin`**.

---

## 11. Step 9: Stalwart Automatic DNS, ACME Certificates, Service Hostnames

### 11.1 DNS Server (Cloudflare)

Create a DNS Server in the admin:
- Type: Cloudflare
- Token: the Cloudflare token from Section 4
- **Initial Propagation Delay: `30000` ms**
  - Stalwart checks through its own DNS resolver whether the TXT record has propagated. If it checks too early, the "not found" answer gets stuck in the negative cache and you get a propagation timeout.
  - This guide uses the local Unbound (Section 6.2), which caches "not found" for only 60 seconds, but keeping this delay is still recommended.

### 11.2 ACME Provider

Create an ACME Provider:
- Let's Encrypt production
- Challenge: **DNS-01**
- DNS Server: the Cloudflare one from the previous step

### 11.3 Domain: example.com

- **Certificate management**: Automatic, ACME provider set to the one from the previous step
  - **Subject Alternative Names: `mta`, `mail`** (names without a dot get the domain appended)
  - ⚠️ **Don't leave it empty**: empty means "domain + wildcard" by default, which is broader than needed and also uses `_acme-challenge.example.com`.
- **DKIM management**: Automatic (the wizard already generated `v1-ed25519-20261126` and `v1-rsa-20261126`)
- **DNS management**: Automatic, DNS Server set to Cloudflare
  - **Publish records, checked**: `mx`, `dkim`, `tlsRpt`
  - **Unchecked**:
    - `srv`: it only publishes 6 records (`_jmap`, `_caldavs`, `_carddavs`, `_imaps`, `_pop3s`, `_submissions`), no `_submission` for 587, and all with priority 0. Done manually instead, see Section 12
    - `spf`: it would write `v=spf1 mx -all`
    - `dmarc`: maintained manually instead
    - `mtaSts`, `autoConfig`, `autoConfigLegacy`, `autoDiscover`: their CNAMEs would point to `mta`; done manually instead, see Section 12. `autoConfig` also publishes PACC (`ua-auto-config`, an IETF draft with almost no client support), which we don't use
    - `caa`, `tlsa`
  - Unchecking only stops publishing the DNS records. Stalwart still serves autoconfig, autodiscover and the MTA-STS policy file over HTTP (verify with the curl commands in Section 12 afterwards).
- **Report address**: `mailto:postmaster@example.com` (TLS-RPT reports go here, see 14.1)

### 11.4 Service Hostnames (Advertised Services, in System settings)

Set the hostname of every service (IMAP, POP3, Submission, JMAP, CalDAV, CardDAV, etc.) to **`mail.example.com`**.
- This controls the content of the autoconfig and autodiscover XML that Stalwart serves. Without this change, the XML says `mta.example.com`.
- SRV records are not controlled here; see Section 12.

### 11.5 Publish DNS and Issue the Certificate

1. Create a **DnsManagement** task: action `updateRecords`, domain example.com, and check **Renew Certificate on Success**.
2. Watch the logs:
   ```bash
   docker logs -f stalwart 2>&1 | grep -E 'acme\.|dns\.record'
   ```
   - A `dns.record-propagation-timeout` (WARN) along the way is **not a failure**; Let's Encrypt still validates after the wait.
   - Roughly 5 minutes per name, about 10 minutes for two.
   - `acme.order-completed ... hostname = ["mail.example.com", "mta.example.com"]` means success.
   - **Don't restart Stalwart during this.** A restart interrupts the process; it resumes afterwards but takes longer.
3. The task disappears from the list once it finishes. That's normal.
4. In the system TLS settings, set this certificate as the **Default certificate**. Connections without SNI (some senders connecting to port 25) use it.

### 11.6 Verify

```bash
dig +short MX example.com               # 10 mta.example.com.
dig +short SRV _imaps._tcp.example.com  # 0 1 993 mail.example.com.
dig +short TXT _smtp._tls.example.com   # v=TLSRPTv1; rua=mailto:postmaster@example.com
# IMAPS 993: certificate names include mail.example.com and mta.example.com
echo | openssl s_client -connect mail.example.com:993 -servername mail.example.com 2>/dev/null | openssl x509 -noout -subject -issuer -ext subjectAltName
# Submission port 587 (STARTTLS)
echo | openssl s_client -connect mail.example.com:587 -starttls smtp -servername mail.example.com 2>/dev/null | openssl x509 -noout -issuer
# Inbound port 25 (STARTTLS): the certificate other servers see when delivering to you
echo | openssl s_client -connect mta.example.com:25 -starttls smtp -servername mta.example.com 2>/dev/null | openssl x509 -noout -issuer
# Port 25 without SNI, tests the Default certificate
echo | openssl s_client -connect 203.0.113.10:25 -starttls smtp 2>/dev/null | openssl x509 -noout -issuer
```

All of the above should show `issuer=... Let's Encrypt`.

**Stalwart does not delete outdated records.** After you uncheck a record type, whatever it published before stays in Cloudflare and has to be changed or deleted by hand. After changing MX, run the DnsManagement task again manually.

---

## 12. Step 10: Manual DNS Records (example.com zone)

| Type | Name | Content | Notes |
|---|---|---|---|
| TXT | `_spf` | `v=spf1 a:mta.example.com include:mxroute.com -all` | Shared SPF: `a:` covers both A and AAAA, so it doesn't change when the IP does |
| TXT | `@` | `v=spf1 include:_spf.example.com -all` | Only one `v=spf1` record allowed |
| TXT | `mta` | `v=spf1 a -all` | SPF for HELO (receivers check this when a bounce has an empty MAIL FROM) |
| TXT | `_dmarc` | `v=DMARC1; p=reject; rua=mailto:postmaster@example.com` | Every sending path has aligned DKIM; reports go to postmaster (see 14.1) |
| CNAME | `autoconfig` | `mail.example.com` | Grey cloud |
| CNAME | `autodiscover` | `mail.example.com` | Grey cloud |
| CNAME | `mta-sts` | `mail.example.com` | Grey cloud |
| TXT | `_mta-sts` | `v=STSv1; id=<policy id>` | See Section 13 |
| SRV | `_imaps._tcp` | `0 1 993 mail.example.com` | |
| SRV | `_pop3s._tcp` | `10 1 995 mail.example.com` | |
| SRV | `_submissions._tcp` | `0 1 465 mail.example.com` | |
| SRV | `_submission._tcp` | `5 1 587 mail.example.com` | |
| SRV | `_jmap._tcp` | `0 1 443 mail.example.com` | |
| SRV | `_caldavs._tcp` | `0 1 443 mail.example.com` | |
| SRV | `_carddavs._tcp` | `0 1 443 mail.example.com` | |

SRV priority: lower numbers win. IMAP (0) ranks before POP3 (10), and 465 (0) before 587 (5), so clients that support SRV prefer IMAP and 465.

```bash
dig +short TXT example.com _spf.example.com _dmarc.example.com mta.example.com
for s in imaps pop3s submissions submission jmap caldavs carddavs; do echo -n "_$s: "; dig +short SRV _$s._tcp.example.com; done
dig +short CNAME autoconfig.example.com autodiscover.example.com mta-sts.example.com   # all mail.example.com.
curl -s https://autoconfig.example.com/mail/config-v1.1.xml | grep hostname        # mail.example.com
curl -s -X POST https://autodiscover.example.com/autodiscover/autodiscover.xml | grep -i server
```

---

## 13. Step 11: MTA-STS (enforce)

Admin **Settings → MTA → Inbound → MTA-STS**:
- Policy Application: **Enforce**
- Max lifetime: **7 days**
- MX Patterns: **leave empty** (it uses the MX from system settings automatically, i.e. `mta.example.com`)

DNS records are maintained by hand (table in Section 12):
- `mta-sts` CNAME → `mail.example.com`
- `_mta-sts` TXT: `v=STSv1; id=<policy id>`
  - The id is any alphanumeric string up to 32 characters; a date-time like `20261126T2100` works well.
  - Receivers only re-download the policy file when they see the id change.
  - **Whenever you change the policy** (mode, mx, max_age), change the id to a new value, and update `_mta-sts` for every customer domain as well.

```bash
curl -s https://mta-sts.example.com/.well-known/mta-sts.txt  # version: STSv1 / mode: enforce / mx: mta.example.com / max_age: 604800
dig +short TXT _mta-sts.example.com                          # "v=STSv1; id=<policy id>"
```

⚠️ With enforce on, receiving mail depends on two certificates staying valid: the `mta.example.com` certificate (renewed automatically by Stalwart) and the nginx certificate for `mta-sts.example.com` (renewed automatically by acme.sh). If either expires, the big providers stop delivering to you.

---

## 14. Step 12: Accounts and Aliases

**Management → Directory → Accounts**:
- Create your everyday account, e.g. `you@example.com`.
- Create a separate account **`postmaster@example.com`** just for system mail (bounce notices, complaints, DMARC and TLS-RPT reports), so your personal mailbox stays clean.

Fill in the new account form like this (same for personal accounts):

| Field | Value | Notes |
|---|---|---|
| Account type | **User account** | Needs its own login and mailbox. A Group account is a group (mail is distributed to members); a Resource account is for rooms, equipment and similar |
| Username | `postmaster` | Only the part before the `@` |
| Domain | `example.com` | The address is Username + Domain, i.e. `postmaster@example.com`. A customer domain's postmaster uses the customer domain, so there is no name clash |
| Full Name | `Postmaster` | Optional, the display name on outgoing mail |
| Email → Email Aliases | See the table below | Click **Add item** once per alias: Local Part is the part before the `@` (e.g. `abuse`), Domain is `example.com`, check Enabled; Description is optional (e.g. "complaints"). You can add them while creating the account |
| Authentication → Credentials | **Add item**: Type Password, Password a long random one (save it in your password manager); leave OTP Authentication URI, Expiration Date and Allowed IPs **empty** | With Allowed IPs set, login only works from those IPs; with OTP set, two-factor is required and mail clients need a separate app password |
| Quota | See "Quotas" below | |

Aliases:

| Address | Basis | Purpose |
|---|---|---|
| `postmaster@` (the account itself) | **Mandatory** per RFC 5321 | Mail delivery problems; this guide's DMARC and TLS-RPT reports go here too |
| `abuse@` | RFC 2142 | Spam and abuse complaints |
| `webmaster@` | RFC 2142 | Website-related (admin, webmail) |
| `hostmaster@` | RFC 2142 | DNS-related |
| `security@` | RFC 2142 | Security reports |
| `administrator@` | CA/B Baseline Requirements | Reserved, not actually used (see below) |

- **No need to add `admin@example.com`**: the setup wizard already created the `admin@example.com` administrator account, so that address is already yours. Keep it for admin login only and don't hang postmaster's aliases on it: the admin account has the highest privileges, so the less mail it receives and the less it's exposed, the safer.
- **Why reserve addresses like `admin@`**: before issuing a certificate, a CA has to verify that you control the domain. One allowed method is sending a validation email to one of five fixed addresses: `admin@`, `administrator@`, `webmaster@`, `hostmaster@`, `postmaster@`; whoever receives it and clicks the link passes. Let's Encrypt doesn't use this method, but many paid CAs do. Whoever can receive mail at these addresses could get a certificate issued for your domain. So these five addresses must **only ever be held by you (the admin account itself, or aliases of postmaster) and never assigned to any user**. The same goes for customer domains.
- Business addresses like `info@`, `sales@` and `support@` (also in RFC 2142) can be created as needed. `noc@`, `ftp@`, `news@`, `uucp@` and `www@` correspond to services you don't run, so skip them.
- **Set a quota on every account**: account → Quotas → **Maximum disk space allocated (bytes)**, enter `5368709120` (5 GB). The other items (contacts, files, number of app passwords, etc.) can be left alone.
  - Stalwart has no per-domain or global default quota; empty means unlimited, and the disk is only 30 GB.
  - When over quota, incoming mail is queued first (the sender gets a temporary 451 error) and delivered once space frees up; it only bounces after the queue lifetime expires.
  - Per-customer overall limits (Tenants) are an Enterprise feature.
  - Reference: [Quotas](https://stalw.art/docs/auth/authorization/quotas/)

| Limit | Bytes |
|---|---|
| 2 GB | `2147483648` |
| 5 GB | `5368709120` |
| 10 GB | `10737418240` |

### 14.1 DMARC / TLS Report Analysis

Gmail, Outlook and others send daily DMARC aggregate reports (XML) and TLS-RPT reports (JSON) to `postmaster@example.com` (the address in the `_dmarc` record from Section 12 and in the `_smtp._tls` record published from the Report address in Section 11). Stalwart parses them itself and **intercepts reports sent to `postmaster@*` by default**, which is why the report address is postmaster rather than a separate `dmarc@` address.

**Settings › MTA › Reports › General**:
- **Inbound report addresses**: keep the default `postmaster@*` and add **`abuse@*`**. `*` matches every hosted domain, so future customer domains are covered automatically.
  - `postmaster@`: where our DMARC and TLS-RPT reports go.
  - `abuse@`: optional; not very useful, but harmless. Only complaints in the standard ARF format are parsed (mostly from feedback loops (FBL) you sign up for); hand-written complaints from people aren't ARF and are delivered to the mailbox as usual.
  - Only messages that really contain a report are intercepted and parsed; ordinary mail to these addresses is delivered as usual.
- **Forward** (`inboundReportForwarding`): on by default, so reports are still delivered to the mailbox after parsing. Turn it off if you don't want a pile of XML attachments every day and only view reports in the admin.
- Click **Reload settings** after saving.

View them under **Management › Reports › Inbox**, split into DMARC, TLS and ARF (complaints), each report showing the SPF, DKIM and DMARC results per sending IP.
- Kept for 30 days by default; change it under **Settings › Storage › Data Retention** (`holdMtaReportsFor`).
- Interception doesn't create addresses for you: `postmaster@` and `abuse@` must already exist as an account or alias (created above).
- When parsing has issues, the log shows WARNs like `incoming-report.dmarc-report-with-warnings`.
- Check the next day: if Reports › Inbox › DMARC has reports from Google and others, it's working.

**Want summary charts (optional)?** Stalwart only shows reports one by one, with no trends or per-source summary. Since DNS is on Cloudflare, you can turn on **Cloudflare DMARC Management**:
1. Cloudflare dashboard → pick the domain → **Email → DMARC Management → Enable DMARC Management**.
2. When it detects the existing `_dmarc` record, it **adds** a Cloudflare address to `rua`. The original `mailto:postmaster@example.com` stays, so both sides receive reports.
3. Check the record afterwards: `dig +short TXT _dmarc.example.com` should show two `mailto:` entries, with `p=reject` unchanged.
4. Apex domains only. Customer domains enable it in their own Cloudflare accounts.

Self-hosting parsedmarc on a 1 GB VPS isn't recommended: it needs Elasticsearch/OpenSearch and there isn't enough memory.

References: [Stalwart report analysis](https://stalw.art/docs/mta/reports/analysis/), [Cloudflare DMARC Management](https://developers.cloudflare.com/dmarc-management/enable)

---

## 15. Step 13: Bulwark Webmail

### 15.1 On the Stalwart Side

- **Settings → Network → HTTP → Security**: enable **Permissive CORS policy**
  - webmail and mail are different origins; without this the browser shows "The mail server works, but it does not allow sign-ins from this website".
- **Settings → Network → HTTP → General → Proxy**: Client IP source **X-Forwarded-For**, Trusted proxy hops **1**
  - Without this, every web login looks like it comes from 127.0.0.1, and a brute-force attempt could get 127.0.0.1 banned, locking everyone out.
- **Restart Stalwart** after saving; a Reload alone doesn't always apply HTTP-layer settings:
  ```bash
  cd /srv/stalwart && docker compose restart stalwart
  ```

### 15.2 Deploy

Cloudflare: the `webmail` CNAME → `mail.example.com` (grey cloud) was already added in Section 4.

```bash
mkdir -p /srv/bulwark/data && cd /srv/bulwark
chown 1001:1001 data
cat > .env <<EOF
SESSION_SECRET=$(openssl rand -hex 32)
ADMIN_PASSWORD=$(openssl rand -base64 18)
EOF
chmod 600 .env
```

`/srv/bulwark/compose.yaml`:
```yaml
services:
  bulwark:
    image: ghcr.io/bulwarkmail/webmail:latest
    container_name: bulwark
    restart: unless-stopped
    ports:
      - "127.0.0.1:3000:3000"
    env_file: .env
    environment:
      JMAP_SERVER_URL: https://mail.example.com
      SETTINGS_SYNC_ENABLED: "true"
      TRUSTED_PROXY_DEPTH: "1"
      BULWARK_TELEMETRY: "off"
    volumes:
      - ./data:/app/data
    healthcheck:
      test: ["CMD", "wget", "-q", "--spider", "http://127.0.0.1:3000/api/health"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 20s
```

```bash
docker compose up -d
sleep 20; curl -s http://127.0.0.1:3000/api/health; echo  # {"status":"healthy"}
docker stats --no-stream bulwark                          # about 156 MiB in practice
```

### 15.3 nginx: `/etc/nginx/conf.d/webmail.example.com.conf`

Webmail's port 80 is already in `mail.example.com.conf`; only 443 is added here.

```nginx
server {
    listen 443 ssl;  listen [::]:443 ssl;
    listen 443 quic; listen [::]:443 quic;
    server_name webmail.example.com;

    ssl_certificate     /etc/nginx/ssl/mail.example.com/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/mail.example.com/key.pem;
    include snippets/https-headers.conf;

    include snippets/acme.conf;
    client_max_body_size 64m;
    include snippets/proxy.conf;

    location / { proxy_pass http://127.0.0.1:3000; }
}
```

```bash
nginx -t && systemctl reload nginx
```

### 15.4 Optional

`https://webmail.example.com/admin` → Authentication → **Set up with Stalwart**. This registers Bulwark as an OAuth client of Stalwart, so web login can use two-factor authentication. You'll need to log in again afterwards.

### 15.5 Verify the Client IP Setting

The `remoteIp` in `auth.success` log entries **always shows 127.0.0.1**. This is known behavior of Stalwart's logging and the maintainer marked it won't fix. What's actually used for banning and rate limiting is the IP from X-Forwarded-For. To verify:
1. In the admin, add `203.0.113.9` (a documentation address) to Blocked IPs, then click **Reload settings** (manual bans only take effect after a reload).
2. Run these two:
   ```bash
   curl -s -o /dev/null -w '%{http_code}\n' -H 'X-Forwarded-For: 203.0.113.9' http://127.0.0.1:8080/jmap/session   # 403
   curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/jmap/session                                     # 200
   ```
3. Remove `203.0.113.9` afterwards and Reload again.

### 15.6 Bulwark Admin: Branding and User Policy

**Login**: `https://webmail.example.com/admin`, with the password randomly generated at deploy time:
```bash
grep ADMIN_PASSWORD /srv/bulwark/.env
```
To change it: `sed -i 's|^ADMIN_PASSWORD=.*|ADMIN_PASSWORD=NEW_PASSWORD|' /srv/bulwark/.env && cd /srv/bulwark && docker compose up -d` (the new password must not contain spaces or `|`).

**Branding (Admin → Branding; takes effect immediately and can be set per domain)**
- App name, Favicon, Login logo (64×64 box by default), App logo (32×32 in the sidebar), company name and link on the login page.
- Give each customer domain (e.g. `webmail.client.com`) its own branding.
- Formats: SVG/PNG/JPEG/WebP/ICO ≤ 2 MB, background images ≤ 5 MB; PNG icons at least 512×512.
- Imprint URL is the site-operator page required by German and Austrian law. Elsewhere you usually don't need it; leave it empty.
- Forgot password URL: put the customer's contact page (so users ask their admin for a reset). **Don't put mail.example.com**: someone who forgot their password can't log in there, and Stalwart has no self-service recovery.

How to fill in each customer domain's branding (the value must show **domain** next to it, meaning it applies only to that domain):

Prepare the images first: A. square logo PNG 512×512, opaque white background (for the PWA icon); F. square logo PNG 512×512, transparent background (for the browser tab icon; a white background shows a white edge on dark tab bars); B. logo PNG/SVG 200–400 wide; C. background photo JPEG 1920 wide, < 1 MB (optional).


| Section | Field | Value |
|---|---|---|
| Images | Favicon | Image F (transparent) |
| | App logo / Login logo (light) | Image B |
| | App logo / Login logo (dark) | Fill these too: if left empty they fall back to Bulwark's default logo, not the light version. Use a dark-background version of image B (light text); if the logo reads fine on dark backgrounds, just use image B again |
| Login page | Layout | Centered without a background image; Split with one, Darken 20–30% |
| PWA | Icon | Image A (must be a 512 PNG, not WebP; iPhone fills transparency with black) |
| | Notification badge, Screenshots | Leave empty |
| | Short name | ≤ 12 characters, e.g. `Client Mail` |
| | Theme colour | The customer's main brand color (client: `#0c2f53`, the dark blue of the logo) |
| | Background colour | `#ffffff` |
| Company | Company name / website | Customer's full name / website |
| | Privacy policy URL | If they have one |
| | Imprint URL | Leave empty |
| | Login email placeholder | `name@<customer-domain>` |
| | Forgot password URL | Customer contact page, or leave empty |
| Accessibility and help | All | Leave empty (Leichte Sprache and DGS are German requirements) |

After saving, open `webmail.<customer-domain>` and `webmail.example.com` to confirm the brandings don't affect each other.
- The initials in the circle at the top right (e.g. AB) are the account avatar, not the logo, and there's currently no way to upload one.
- The server address under Advanced on the login page always shows `https://mail.example.com` (`JMAP_SERVER_URL` in compose). All domains share one Bulwark and Stalwart's OAuth only accepts this address, so it **can't be changed to the customer domain**.

**User policy (Users → Features and settings; Applies to: Everyone or a specific domain)**

| Where | Setting | Why |
|---|---|---|
| Recipient directory | Check **Own domains only** | Otherwise customers can see other customers' accounts in recipient suggestions |
| Recipient directory → Hidden accounts | Service accounts like `noreply, spam` | Keeps them out of the address book |
| Features | **Any sender address** off | Users can only send as their own identities |
| Features | **Remote pictures through this server** on | Senders' tracking pixels only see the server IP |
| Features | Files (WebDAV storage) | Optional. Files count against the mailbox quota; turn it off if the disk is small |
| Features | **S/MIME** off | Requires buying certificates; neither personal Gmail nor regular Workspace supports it |
| Features | Tasks | Optional; turn it off for a cleaner UI |

**Directory isolation limits**: Own domains only only applies to webmail. By default Stalwart lets every user query all accounts via JMAP (`jmapPrincipalQuery`) and CardDAV (`davPrincipalSearch`), and the free edition can't isolate by domain (Tenants are Enterprise). IMAP/SMTP-only clients can't query them; apps like Mailtemi or DAVx⁵ might, so test it.

**Optional**
- Pin the version: change `ghcr.io/bulwarkmail/webmail:latest` to a specific version and upgrade manually after reading the release notes.
- `BULWARK_UPDATE_CHECK=off`: don't check for new versions.
- `NO_THIRD_PARTY_TRAFFIC=true` is **not recommended**: it also turns off mobile push (the official relay) and sender icons.

References: [Customization](https://bulwarkmail.org/docs/guides/customization), [Admin](https://bulwarkmail.org/docs/guides/admin), [Environment variables](https://bulwarkmail.org/docs/getting-started/configuration/environment-reference)

---

## 16. Step 14: MXroute Relay (Primary Route)

### 16.1 MXroute Control Panel

1. Domains → add `example.com`.
2. Click the gear icon to open Settings:
   - **Set Mail Hosting to Mail hosted elsewhere**: mail is still received on your own server, MXroute won't treat the domain as local, and sender verification passes. With this set, the relay account can send as any address on the domain, **no need to enable Alias Sending** (tested).
   - Click Save Changes, then reopen the settings page to confirm it saved.
3. Email Accounts → create `relay@example.com`, used only for SMTP login.
4. DNS → Email DNS Records: **copy only the DKIM record** and add it in Cloudflare as a TXT named `x._domainkey`. **Don't use the MX records MXroute gives you.**
5. On the Email Clients page, note the SMTP hostname (something like `xxx.mxrouting.net`).

### 16.2 Stalwart: Route

**Settings → MTA → Outbound → Routes → Create** (Relay):

| Field | Value |
|---|---|
| Name | `mxroute` |
| Host | MXroute's SMTP hostname |
| Port | `465` |
| Implicit TLS | On |
| Allow invalid certs | Off |
| Auth username | `relay@example.com` |
| Auth secret | Value, enter the password |

### 16.3 Stalwart: Routing Rules

**Settings → MTA → Outbound → Strategy → Route**, evaluated top to bottom, first match wins:

| # | if | then |
|---|---|---|
| 1 | Local domains (the existing rule, keep it first) | `'local'` |
| 2 | `sender_domain == 'example.com' && retry_num < 2` | `'mxroute'` |
| else | | `'mx'` |

Click Reload settings after saving.

- `retry_num` counts from 0. `< 2` means the first two attempts go through MXroute, then it switches to direct delivery from the server.
- **Only temporary failures are retried and switch routes.** Permanent failures bounce immediately; they don't fall back to direct delivery:

  | What happens at MXroute | SMTP reply | Result |
  |---|---|---|
  | Can't connect, timeout, service outage | No reply / 4xx | Retried; direct delivery from the 3rd attempt on |
  | Over 400 messages/hour | Usually 4xx | Same as above (direct delivery works normally, just with less reputation than MXroute). The rate limits in 16.5 keep you under it in normal use |
  | Recipient doesn't exist, message judged as spam | 5xx | Bounced straight back to the sender |
  | Wrong relay account password | 535 | Nothing going through MXroute gets out, **and there's no alert**; you catch it with the log check in Section 20 |
- To use MXroute exclusively: change rule 2 to `sender_domain == 'example.com'`.
- **Rules must be written per sender domain**: `relay@example.com` can't send on behalf of other domains. Domains with no matching rule, and bounces (empty sender), are always delivered directly.

### 16.4 Known Behavior

- Recipients will see `X-Authenticated-Id: relay@example.com` in the headers. MXroute adds it, you can't remove it on your side, and it doesn't affect delivery.
- Mail sent through MXroute carries 3 DKIM signatures: `x` (MXroute), RSA and ed25519. Gmail showing ed25519 as `neutral (no key)` is normal, because Gmail doesn't support ed25519.

### 16.5 Per-Sender Sending Rate Limits

MXroute limits **each address to 400 messages per hour**, and deliberately working around it gets the account suspended ([MXroute limits](https://docs.mxroute.com/docs/presales/limits.html)). This guards against one customer's leaked password being used to send spam and taking down the whole MXroute account.

**Settings › MTA › Rates & Quotas › Outbound Rate Limits → Create**:
- Description: `Per sender 300/h (MXroute 400/h)`
- Keys: check only **Sender**
- Rate limit: `300` per `1` Hours
- Match condition: `is_local_domain(sender_domain) && !is_local_domain(rcpt_domain)`
- Enabled: checked

Then create a second one, limiting **per sender domain**. MXroute's 400/hour is counted per **authenticated relay account**, and everyone on a domain shares the single `relay@<domain>` account, so they share the quota. With only the "300 per person" rule above, several people sending at once could add up to more than 400:
- Description: `Per domain 350/h (MXroute relay 400/h)`
- Keys: check only **Sender domain**
- Rate limit: `350` per `1` Hours
- Match condition: `is_local_domain(sender_domain) && !is_local_domain(rcpt_domain)`
- Enabled: checked

Reload settings after saving.

- Both apply at the same time: at most 300 per person and 350 per domain. The margin of 50 is there because MXroute's docs don't say clearly whether the 400 counts messages or recipients.
- What the condition does: all mail Stalwart receives (including mail coming in from outside) goes into the same queue first and is then routed to local or relay. The docs don't say clearly whether rate limits count local deliveries, so only mail "from a local domain to an external domain" is limited; incoming mail and internal mail are unaffected.
- Mail over the limit isn't bounced. It stays in the queue marked `Rate limited` and goes out automatically once quota frees up. The log shows `delivery.rate-limit-exceeded`.
- After adding them, send a few messages from two mailboxes to confirm they're counted per sender.
- References: [Outbound rate limits](https://stalw.art/docs/mta/outbound/rate-limit/), [Expression functions](https://stalw.art/docs/configuration/expressions/functions/), [Queue variables](https://www.stalw.art/docs/ref/expression/variable/mta-queue-host-variable)

---

## 17. Step 15: Test Checklist

- [ ] 10/10 on mail-tester.com (I got 10/10)
- [ ] Mail to Gmail:
  - [ ] Went through MXroute: the `Received: from` of the Gmail hop is an MXroute server (not your server's IP), and there's a passing DKIM signature with `s=x`
  - [ ] SPF, DKIM and DMARC all PASS
  - [ ] Landed in the inbox
- [ ] Reply from Gmail to your own address arrives
  - [ ] In that reply's source, `X-Spam-Result` has no `_BLOCKED` at all (blocklist lookups work, Section 6.2), and real answers like `RCVD_IN_DNSWL_NONE` show up
- [ ] Thunderbird with just address and password detects `mail.example.com` automatically
- [ ] Webmail logs in, sends and receives, and new mail shows up without refreshing the page
- [ ] example.com added to Google Postmaster Tools
- [ ] The next day, reports from Google and others show up under Management › Reports › Inbox › DMARC (14.1)

---

## 18. Adding Customer Domains (the mail.<customer-domain> Model)

Using `client.com` as the example; for other domains just replace `client.com`.

### Design

| Item | Value | Certificate |
|---|---|---|
| MX | `mta.example.com` (shared, matches PTR and HELO) | Stalwart already has it |
| Client IMAP/SMTP | **`mail.client.com`**: 993, 465, 587 | Stalwart ACME, SAN only `mail` (DNS-01) |
| HTTPS (JMAP/DAV) | `mail.client.com` → nginx → Stalwart | acme.sh (only the names used) |
| Autoconfig | `autoconfig.client.com`, `autodiscover.client.com`: nginx serves **static XML** | acme.sh |
| SRV | Added **manually**, pointing to `mail.client.com` | — |
| MTA-STS | `mta-sts.client.com` → nginx → Stalwart (global enforce policy) | acme.sh |
| Webmail | `webmail.client.com` (optional, shares the same Bulwark as example) | acme.sh |
| Outbound | First two attempts via MXroute `relay@client.com`, direct delivery if both fail | — |

Why SRV and autoconfig are manual: the SRV records and autoconfig that Stalwart v1 generates always contain the global hostname `mail.example.com`.

### 18.0 Check the Current State First

```bash
dig +short MX client.com; dig +short TXT client.com; dig +short NS client.com
```
- MX already has a value: the domain is currently receiving mail elsewhere. Migrate the mailboxes first, then change MX.
- NS isn't Cloudflare: DNS-01 won't work, see 18.9.

### 18.1 Cloudflare Token

First check which Cloudflare account the customer domain is in:

- **Same account as example.com** (or your login can manage both accounts): just add `client.com` to the existing token's Zone Resources. A user-level token can pick zones across accounts.
- **A different Cloudflare account** (the case for client.com): create a separate token in that account from the Edit zone DNS template, with only client.com selected; both acme.sh and Stalwart use it. Note down client.com's Zone ID as well.

### 18.2 MXroute

1. Domains → add `client.com` → gear icon: **Mail hosted elsewhere**, Save, then reopen to confirm.
2. Create `relay@client.com`.
3. Copy only the DKIM record (`x._domainkey`).

### 18.3 Cloudflare Records (client.com zone, all grey cloud)

| Type | Name | Content |
|---|---|---|
| CNAME | `mail` | `mail.example.com` |
| CNAME | `autoconfig` | `mail.example.com` |
| CNAME | `autodiscover` | `mail.example.com` |
| CNAME | `webmail` | `mail.example.com` (optional) |
| CNAME | `mta-sts` | `mail.example.com` |
| TXT | `_mta-sts` | `v=STSv1; id=<same as example.com>` (the MTA-STS policy is global, so all domains share one id) |
| TXT | `@` | `v=spf1 include:_spf.example.com -all` |
| TXT | `_dmarc` | `v=DMARC1; p=reject; rua=mailto:postmaster@client.com` |
| TXT | `x._domainkey` | The DKIM from MXroute |
| SRV | `_imaps._tcp` | `0 1 993 mail.client.com` |
| SRV | `_pop3s._tcp` | `10 1 995 mail.client.com` |
| SRV | `_submissions._tcp` | `0 1 465 mail.client.com` |
| SRV | `_submission._tcp` | `5 1 587 mail.client.com` |
| SRV | `_jmap._tcp` | `0 1 443 mail.client.com` |
| SRV | `_caldavs._tcp` | `0 1 443 mail.client.com` |
| SRV | `_carddavs._tcp` | `0 1 443 mail.client.com` |

DMARC and TLS-RPT reports go to the customer's own domain (`postmaster@client.com`). Each domain handles its own, so no cross-domain authorization is needed.

If you'd rather collect all reports at `postmaster@example.com`:
- Change rua to `mailto:postmaster@example.com`
- Add an authorization record in the example.com zone: TXT `client.com._report._dmarc` = `v=DMARC1` (RFC 7489 §7.1). Without it, Google and others refuse to send reports to an external domain.

MX, Stalwart's DKIM and TLS-RPT are published automatically by Stalwart (see 18.6); everything else is manual.

### 18.4 nginx: Certificate (DNS-01, Only the Names Used)

```bash
# Always export the token and Zone ID of the account this domain is in first, or it uses example's token and fails
export CF_Token='<token of the client.com account>'
export CF_Zone_ID='<Zone ID of client.com>'
~/.acme.sh/acme.sh --issue --dns dns_cf \
  -d mail.client.com -d autoconfig.client.com -d autodiscover.client.com -d mta-sts.client.com -d webmail.client.com
unset CF_Token CF_Zone_ID
mkdir -p /etc/nginx/ssl/mail.client.com
~/.acme.sh/acme.sh --install-cert -d mail.client.com --ecc \
  --key-file       /etc/nginx/ssl/mail.client.com/key.pem \
  --fullchain-file /etc/nginx/ssl/mail.client.com/fullchain.pem \
  --reloadcmd 'systemctl reload nginx'
```
- If `--ecc` says the certificate can't be found, drop `--ecc` and run it again.
- acme.sh saves the token and Zone ID used this time in the domain's own config file (`SAVED_CF_*` in `~/.acme.sh/mail.client.com_ecc/mail.client.com.conf`). Renewals use each domain's own token, so they don't interfere. To confirm:
  ```bash
  grep SAVED_CF ~/.acme.sh/mail.client.com_ecc/mail.client.com.conf
  ```
- **Export again for every new domain you issue**, even if it's in the same account as example.com, because every domain has a different Zone ID.
- Only the mail-related names are issued; `client.com`, `www.client.com` and `_acme-challenge.client.com` are left alone, so there's no interference with certificates on the customer's web server. Drop `-d webmail.client.com` if you don't use webmail.

### 18.5 nginx: Static Autoconfig and Sites

```bash
mkdir -p /var/www/autoconfig/client.com
cat > /var/www/autoconfig/client.com/config-v1.1.xml <<'EOT'
<?xml version="1.0" encoding="UTF-8"?>
<clientConfig version="1.1">
  <emailProvider id="client.com">
    <domain>client.com</domain>
    <displayName>client.com Mail</displayName>
    <displayShortName>client.com</displayShortName>
    <incomingServer type="imap">
      <hostname>mail.client.com</hostname>
      <port>993</port>
      <socketType>SSL</socketType>
      <authentication>password-cleartext</authentication>
      <username>%EMAILADDRESS%</username>
    </incomingServer>
    <incomingServer type="pop3">
      <hostname>mail.client.com</hostname>
      <port>995</port>
      <socketType>SSL</socketType>
      <authentication>password-cleartext</authentication>
      <username>%EMAILADDRESS%</username>
    </incomingServer>
    <outgoingServer type="smtp">
      <hostname>mail.client.com</hostname>
      <port>465</port>
      <socketType>SSL</socketType>
      <authentication>password-cleartext</authentication>
      <username>%EMAILADDRESS%</username>
    </outgoingServer>
  </emailProvider>
</clientConfig>
EOT
cat > /var/www/autoconfig/client.com/autodiscover.xml <<'EOT'
<?xml version="1.0" encoding="utf-8"?>
<Autodiscover xmlns="http://schemas.microsoft.com/exchange/autodiscover/responseschema/2006">
  <Response xmlns="http://schemas.microsoft.com/exchange/autodiscover/outlook/responseschema/2006a">
    <Account>
      <AccountType>email</AccountType>
      <Action>settings</Action>
      <Protocol>
        <Type>IMAP</Type>
        <Server>mail.client.com</Server>
        <Port>993</Port>
        <DomainRequired>off</DomainRequired>
        <SPA>off</SPA>
        <SSL>on</SSL>
        <AuthRequired>on</AuthRequired>
      </Protocol>
      <Protocol>
        <Type>POP3</Type>
        <Server>mail.client.com</Server>
        <Port>995</Port>
        <DomainRequired>off</DomainRequired>
        <SPA>off</SPA>
        <SSL>on</SSL>
        <AuthRequired>on</AuthRequired>
      </Protocol>
      <Protocol>
        <Type>SMTP</Type>
        <Server>mail.client.com</Server>
        <Port>465</Port>
        <DomainRequired>off</DomainRequired>
        <SPA>off</SPA>
        <SSL>on</SSL>
        <AuthRequired>on</AuthRequired>
      </Protocol>
    </Account>
  </Response>
</Autodiscover>
EOT
```

`/etc/nginx/conf.d/mail.client.com.conf`:

> Naming: a customer domain's mail site file is `mail.<domain>.conf` and its certificate directory is `/etc/nginx/ssl/mail.<domain>/` (matching the certificate's first name). That way, if you later host the domain's website on the same machine (e.g. WordPress with `client.com.conf` and `ssl/client.com/`), file names and certificate paths won't collide.
```nginx
server {
    listen 80; listen [::]:80;
    server_name mail.client.com autoconfig.client.com autodiscover.client.com mta-sts.client.com webmail.client.com;
    include snippets/acme-redirect.conf;
}

# JMAP / CalDAV / CardDAV / MTA-STS → Stalwart
server {
    listen 443 ssl;  listen [::]:443 ssl;
    listen 443 quic; listen [::]:443 quic;
    server_name mail.client.com mta-sts.client.com;
    ssl_certificate     /etc/nginx/ssl/mail.client.com/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/mail.client.com/key.pem;
    include snippets/https-headers.conf;
    include snippets/acme.conf;
    client_max_body_size 64m;
    include snippets/proxy.conf;
    proxy_buffering off; proxy_read_timeout 1h; proxy_send_timeout 1h;
    location / { proxy_pass http://127.0.0.1:8080; }
}

# Client autoconfig (static XML pointing to mail.client.com)
server {
    listen 443 ssl;  listen [::]:443 ssl;
    listen 443 quic; listen [::]:443 quic;
    server_name autoconfig.client.com autodiscover.client.com;
    ssl_certificate     /etc/nginx/ssl/mail.client.com/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/mail.client.com/key.pem;
    include snippets/https-headers.conf;
    include snippets/acme.conf;
    root /var/www/autoconfig/client.com;
    default_type application/xml;

    # Thunderbird and others
    location = /mail/config-v1.1.xml                        { try_files /config-v1.1.xml =404; }
    location = /.well-known/autoconfig/mail/config-v1.1.xml { try_files /config-v1.1.xml =404; }
    # Outlook uses POST; static files return 405 for POST, so turn that into a 200 with the same file
    location ~* ^/autodiscover/autodiscover\.xml$ {
        error_page 405 =200 /autodiscover.xml;
        try_files /autodiscover.xml =404;
    }
    location = /autodiscover.xml { internal; }
    location / { return 404; }
}

# Webmail (optional)
server {
    listen 443 ssl;  listen [::]:443 ssl;
    listen 443 quic; listen [::]:443 quic;
    server_name webmail.client.com;
    ssl_certificate     /etc/nginx/ssl/mail.client.com/fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/mail.client.com/key.pem;
    include snippets/https-headers.conf;
    include snippets/acme.conf;
    client_max_body_size 64m;
    include snippets/proxy.conf;
    location / { proxy_pass http://127.0.0.1:3000; }
}
```
```bash
nginx -t && systemctl reload nginx
```

### 18.6 Stalwart: Add the Domain

**Management → Domains → Create** `client.com`:
- **If client.com is in a different Cloudflare account**, do two things first:
  - Create a DNS Server, named e.g. `cloudflare-client`: Type Cloudflare, Token is the client.com account's token, Initial Propagation Delay 30000
  - Create an ACME Provider, named e.g. `letsencrypt-client`: Let's Encrypt production, DNS-01, DNS Server `cloudflare-client`
  - Domains in the same account just use the existing pair
- **Certificate management**: Automatic, ACME provider set to the one for this domain
  - **Subject Alternative Names: only `mail`**. Don't leave it empty: empty issues `client.com` + `*.client.com` and uses `_acme-challenge.client.com`, which may clash with the certificate on the customer's web server.
- **DKIM**: Automatic
- **DNS management**: Automatic, DNS Server set to the one for this domain
  - **Checked**: `mx`, `dkim`, `tlsRpt`
  - **Unchecked**: `spf`, `dmarc`, `srv`, `mtaSts`, `autoConfig`, `autoConfigLegacy`, `autoDiscover`, `caa`, `tlsa`
- **Report address**: `mailto:postmaster@client.com` (used in the TLS-RPT record)

Then run a DnsManagement task: updateRecords, domain client.com, check Renew Certificate on Success. Wait for `acme.order-completed ... ["mail.client.com"]` in the logs.

The MTA-STS settings page **needs no change**: the policy is global, and with MX Patterns empty it uses `mta.example.com`.

### 18.7 Stalwart: MXroute Route

Create a Relay route `mxroute-client`: same hostname as the example one, port 465, Implicit TLS on, login `relay@client.com`.

In Strategy, add one rule before else:

| if | then |
|---|---|
| `sender_domain == 'client.com' && retry_num < 2` | `'mxroute-client'` |

Click Reload settings after saving.

### 18.8 Accounts and Verification

- Accounts: same as Section 14. Create everyday accounts as needed (e.g. `xxx@client.com`), plus a separate `postmaster@client.com` account with the same aliases as the table in Section 14: `abuse`, `webmaster`, `hostmaster`, `security`, `administrator`, **plus `admin`** (customer domains have no wizard-created admin account, so you have to reserve it yourself). None of these addresses may be given to the customer's staff.
- **Example accounts** (by purpose, mostly shared/role mailboxes):

  | Account | Purpose | Notes |
  |---|---|---|
  | `info@client.com` | Public shared mailbox | |
  | `billing@client.com` | Payments, invoices | Previously on Gmail; migrated with imapsync, Gmail set to auto-forward to the new address |
  | `team@client.com` | A particular team | Same as above |
  | `noreply@client.com` | Sending from the website (WP Mail SMTP in WordPress), logging in to `mail.client.com:465` | No signature (18.11 `sig-skip`) |

  - Migrating from Gmail: use imapsync (create an app password after enabling 2-step verification in Gmail) and keep the originals in Gmail. From Gmail's "All Mail" you only need the unlabeled archived messages (put them in Archive); the rest is already in Inbox and Sent, so lots of crossduplicate skips in imapsync's stats are normal. Afterwards, delete the imapsync directory on the server (including the password files) and revoke the app password.
  - Mail from the first three accounts gets the unified signature from 18.11 (per domain, not per account; the contact address in the signature is the info@client.com from `sig-email`).
  - DMARC and TLS-RPT reports for customer domains are parsed by Stalwart too and shown under Reports in the admin (14.1).
- **Set a quota on every account**, same as Section 14 (Quotas → Maximum disk space allocated (bytes)).

```bash
dig +short MX client.com                                # 10 mta.example.com.
dig +short SRV _imaps._tcp.client.com                   # 0 1 993 mail.client.com.
dig +short TXT _mta-sts.client.com                      # v=STSv1; id=...
dig +short TXT _dmarc.client.com _smtp._tls.client.com  # v=DMARC1; ... and v=TLSRPTv1; ...
# IMAPS 993: must return the mail.client.com certificate (not mail.example.com's)
echo | openssl s_client -connect mail.client.com:993 -servername mail.client.com 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName
# Submission port 465, should also be mail.client.com
echo | openssl s_client -connect mail.client.com:465 -servername mail.client.com 2>/dev/null | openssl x509 -noout -subject
# Autoconfig (Thunderbird): hostname should be mail.client.com
curl -s https://autoconfig.client.com/mail/config-v1.1.xml | grep hostname
# Autodiscover (Outlook): Server should be mail.client.com
curl -s -X POST https://autodiscover.client.com/autodiscover/autodiscover.xml | grep Server
# MTA-STS policy file: the mode and mx lines
curl -s https://mta-sts.client.com/.well-known/mta-sts.txt
```

- Thunderbird with just `xxx@client.com` and the password should detect `mail.client.com` automatically.
- Send to Gmail and confirm it went through MXroute: the `Received: from` of the Gmail hop is an MXroute server (not your server's IP), there's a passing DKIM signature with `s=x`, and SPF, DKIM and DMARC all PASS.

### 18.9 When the Customer's DNS Isn't in Your Cloudflare

- **Stalwart certificate**: switch to HTTP-01. Add `customer-acme.conf` to nginx to forward `/.well-known/acme-challenge/` on port 80 for `mail.<customer-domain>` and similar names to Stalwart's 8080.
- **nginx certificate**: without Cloudflare, dns_cf won't work; use acme.sh's webroot mode (HTTP-01) and list `mail`, `autoconfig`, `autodiscover`, `mta-sts` and `webmail` one by one.
- **All DNS records** are added by the customer by hand, and the customer also has to update the `_mta-sts` TXT record whenever the policy changes.

`/etc/nginx/conf.d/customer-acme.conf` (only add it when needed):
```nginx
server {
    listen 80;
    listen [::]:80;
    server_name ~^(mail|mta|imap|smtp|mta-sts|autoconfig|autodiscover)\..+$;
    location ^~ /.well-known/acme-challenge/ {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
    }
    location / { return 444; }
}
```
Note: once a site file like `mail.client.com.conf` names `mail.<customer-domain>` exactly, nginx prefers that exact name and this regex no longer applies. So for a customer domain that uses HTTP-01, its port 80 server must forward `/.well-known/acme-challenge/` to Stalwart on its own.

### 18.10 Optional: Server-Side Unified Signature

Use this when a customer wants "every outgoing message from this domain to carry a signature automatically". How it works: a system Sieve script runs at the DATA stage and appends the signature to the body, **and DKIM signing happens after that**, so DKIM isn't affected ([Content rewriting](https://stalw.art/docs/mta/rewrite/content/)). It's the same principle as signatures via Microsoft 365 mail flow rules.

> The script is **the generic `signature-engine` script from 18.11**; deployment, assignment rule and rollback are all in 18.11. This section covers the signature layout, the quote-marker list and how it was tested.

Signature layout:
- HTML: a dark blue divider on top; first row has the logo (56×56) next to "organization name + email | website", vertically centered; below it the description in small grey text across the full width; max width 560 pixels. Same layout on desktop and mobile, no media queries (poorly supported by mail clients).
- Plain text: starts with the standard signature delimiter `-- ` (two dashes and a space).
- In email you can't make the logo scale with the text height (Gmail/Outlook ignore the relevant styles), so it has a fixed size.

**Notes**
- Variable names: expressions use `sender_domain` and `authenticated_as`; the Sieve script uses `${envelope.from}` and `${env.authenticated_as}`. **There is no `${env.from}`** (see Section 21).
- Don't set a signature in mail clients as well, or you get two. Copies in the Sent folder don't have the signature (it's added when the server sends the message).
- Replies/forwards: in the HTML part, the script looks for each quote marker in the table below and takes the one that **appears earliest**, inserting the signature before it; if there's none, it goes at the end. It matches HTML structure, not text, so the UI language doesn't matter (in Bulwark's Chinese UI that line reads "在 …，… 写道：").
  - How: `head` starts as the whole body, and every marker found moves the split point earlier (`head` = before the marker, `tail` = from the marker on). After checking all markers, `head` is what the user wrote. It's a linear scan with no combinatorial blowup, and adding a marker means adding one block.
  - **Forward separator lines**: after the markers, it looks in `head` for the first line consisting only of "at least 5 dashes + short text + at least 5 dashes" and, if found, inserts the signature before it (together with the opening `<div>`/`<p>` tag wrapping it). Only the dash shape matters, so it's language-independent: Bulwark's forward separator in all 33 UI languages has the `---------- Forwarded message ----------` shape; Outlook's `-----Original Message-----` / `-----Ursprüngliche Nachricht-----`, QQ Mail's `------------------ 原始邮件 ------------------` and mail.ru's `-------- Пересылаемое сообщение --------` do too. There must be non-dash text in the middle; a plain line of dashes drawn by the user doesn't count. It uses the Sieve `regex` extension (supported by Stalwart, already in the script's require).
  - Risk: if the user writes a dash line with text like `----- note -----` in their own body, the signature goes above that line. Rare; accepted.
  - Why before the "On … wrote:" line: clients like Spark start folding from that line, so a signature below it or at the end gets folded into the "history".
- Plain text:
  - If the message has an HTML version, the plain text version gets the text signature at the end (most clients display the HTML).
  - **Plain-text-only messages** (which is how Bulwark's quick reply box at the bottom sends): stay plain text, only the text signature is added, no conversion to HTML (see "Script notes" in 18.11 for why).
- **Headers of single-part messages** (quick replies, plain-text-only or HTML-only messages): the script saves In-Reply-To, References etc. first, and after rewriting **only restores them if they're actually gone** (`not exists`). Stalwart on the server usually keeps these headers when rewriting, so **don't change this to restore unconditionally**, or every header appears twice and Gmail rejects the message. If References is longer than 990 characters, only the direct parent is kept (so it isn't truncated into a broken ID).
- Variable scope in sieve-rs: a variable has to be `set` in the outer scope first for a value changed inside an `if` block to be visible outside, so the script initializes every variable at the top.

**Quote-marker list** (sources: Proton Mail web client source, Bulwark source, the detection rules and test samples of mailgun/talon and unquotemail, K-9/Thunderbird Android, Mailspring and FairEmail source, plus real messages from public mailing lists):

| Marker (start of the original text in the mail HTML) | Client | Source |
|---|---|---|
| `<p data-reply-quote-start` | Bulwark's "On … wrote:" line in replies | Bulwark source reply-quote-collapse.ts |
| `<div data-quoted-html` | Bulwark quoted/forwarded original | Bulwark source quoted-html.ts |
| `<div class="gmail_quote` | Gmail (incl. gmail_quote_container), K-9/Thunderbird Android, Mailspring (gmail_quote_attribution) | Real samples + K-9, Mailspring source |
| `<div class="gmail_extra"` | Old Gmail | talon samples, Proton rules |
| `<div dir="ltr" class="gmail_attr"` | Gmail quote header line | Real samples |
| `<blockquote class="gmail_quote"` | Gmail, K-9, Mailspring quote body | Real samples + source |
| `<blockquote type="cite"` | Apple Mail / iPhone, Spark, Thunderbird, FairEmail, Roundcube | Real samples, FairEmail source |
| `<div name="messageReplySection"` | Spark | Real samples |
| `<div class="moz-forward-container"` | Thunderbird desktop forwards | quotequail test samples |
| `<div class="moz-cite-prefix"` | Thunderbird quote header line | talon samples, Bulwark/Proton rules |
| `<div class="fairemail_quote"` | FairEmail | FairEmail source |
| `<div id="appendonsend"` | Outlook on the web / new Outlook | Real samples |
| `<hr style="display:inline-block;width:98%"` | Outlook on the web / new Outlook / Outlook mobile divider | Real samples |
| `<div id="divRplyFwdMsg"` | Outlook on the web / new / mobile | Real samples |
| `<div id="mail-editor-reference-message-container"` | Outlook mobile, Outlook for Mac | Bulwark/Proton/unquotemail rules |
| `<div style="border:none;border-top:solid #E1E1E1` | Outlook desktop (Word engine) | Real samples |
| `<div style='border:none;border-top:solid #E1E1E1` | Outlook desktop (single-quote variant) | Proton rules |
| `<div style="border:none;border-top:solid #B5C4DF` | Outlook 2007/2010 | talon samples |
| `<div style='border:none;border-top:solid #B5C4DF` | Outlook 2007/2010 (single-quote variant) | talon samples |
| `<div style="border:none;border-block-start:solid #E1E1E1` | Outlook desktop (newer variant) | Proton rules |
| `<div style='font-size:10.0pt;font-family:"Tahoma","sans-serif";padding:3.0pt 0in 0in 0in'>` | K-9 / Thunderbird Android (Outlook-style quote header) | K-9 source |
| `<hr size=3 width="100%" align=center tabindex=-1>` | Outlook 2003 | talon samples |
| `<hr id="stopSpelling">` | Hotmail / Windows Live Mail | talon samples |
| `<hr id="replySplit"` | Old Outlook Express family | Proton rules |
| `<div style="padding-top: 5px; border-top-color: rgb(229, 229, 229); border-top-width: 1px; border-top-style: solid;">` | Windows 10 Mail | talon samples |
| `<div class="yahoo_quoted"` | Yahoo | Proton/talon rules |
| `<div class=yahoo_quoted` | Yahoo (unquoted variant) | talon samples |
| `<p class="yahoo-quoted-begin"` | Yahoo | unquotemail rules |
| `<blockquote class="iosymail"` | Yahoo iOS | Proton rules |
| `<div class="protonmail_quote"` | Proton Mail | Proton source |
| `<blockquote class="protonmail_quote"` | Proton Mail | Proton source |
| `<blockquote class="tutanota_quote"` | Tuta | unquotemail rules |
| `<div class="zmail_extra_hr"` | Zoho | unquotemail rules |
| `<div class="zmail_extra"` | Zoho | Proton/unquotemail rules |
| `<div title="beforequote:::"` | Zoho | unquotemail rules |
| `<div id="divNeteaseMailCard"` | NetEase 163/126 (before the quote header line) | Real message samples |
| `<blockquote id="isReplyContent"` | NetEase 163/126 replies | Real message samples, Proton rules |
| `<div id="isForwardContent"` | NetEase 163/126 forwards | Proton rules |
| `<div style="font-size: 12px;font-family: Arial Narrow;padding:2px 0 2px 0;">` | QQ Mail / Foxmail "------ Original ------" | Real message samples |
| `<div name="quote"` | GMX / web.de | Proton rules |

Cases it can't detect (the signature goes at the end, possibly below the quote):
- Some Outlook 2010 builds: the quote header is just "From: … Sent: …" text in a plain paragraph, with no structural marker.
- Clients that only use a bare `<blockquote>` without attributes, like mail.ru and Yandex: not matched, to avoid treating a quote block the user wrote in their own body as history.
- **Replies** from mail.ru and Yandex still aren't detected (their **forwards** have a dash separator line and are detected now).

**How it was tested** (repeat after changing the script):
- A small Rust program that calls `sieve-rs` (0.7.3), the Sieve engine Stalwart uses, ran the script on real message samples: 37 messages from Gmail, Outlook web/desktop, Apple Mail, Spark, QQ Mail, NetEase, Thunderbird, Yahoo, Hotmail, Outlook 2003/2007, Windows Mail and others, plus constructed samples: Bulwark reply/new message/quick reply, with attachments, HTML only, no Content-Type, very long References, etc.
- Checks: signature appears exactly once, placed before the quote, attachments unchanged, In-Reply-To/References preserved, unauthenticated incoming mail untouched. All passed.
- The script was generated and tested with the author's local generator and sieve-rs test program (not published with this guide); the test method is described in 18.11.
- Known behavior, not handled: when replying via the reply icon, Bulwark leaves an empty line between the body and the quote, so there's one more blank line above the signature than with quick reply. Delete that line when replying if it bothers you.
- Logo: PNG, 168×168 (3× the 56×56 display size), opaque white background, < 30 KB, uploaded to the customer's website; make sure the URL ends in `.png`. Don't use WebP (old Outlook won't display it). When the recipient blocks external images, the logo spot is empty and the text shows as usual.
- Mail sent from webmail (Bulwark, JMAP) also goes through the DATA stage; confirmed in testing (new messages, replies and quick replies all get the signature).
- To remove it: delete the corresponding entry in the DATA Stage and Reload. The script can stay.

### 18.11 The Generic Signature Script signature-engine (Shared by All Domains)

**Idea**: separate logic from content. All domains share one script, and each domain's signature content lives in Stalwart's In-Memory Key-Values, so adding a domain doesn't mean copying or editing the script. The full script is at the end of this section.

**Signature fields** (Settings › Lookups › In-Memory Key-Values; namespace = field name, key = lowercase domain, "Glob pattern" unchecked):

| namespace | Content | Required |
|---|---|---|
| `sig-org` | Organization name. Domains without this entry get no signature | Yes |
| `sig-email` | Contact email | No |
| `sig-web` | Website, without `https://` (added to the link automatically) | No |
| `sig-desc` | Description (small grey text) | No |
| `sig-logo` | Logo image URL (PNG, 168×168, see 18.10) | No |
| `sig-color` | Main color, e.g. `#1f3b73`; defaults to `#1f3b73` | No |
| `sig-skip` | Exclusion list: the part before the `@` of accounts that get no signature, comma-separated, e.g. `noreply` or `noreply,wordpress`. For website/application sending accounts | No |

- Enter plain text; the script escapes `&` `<` `>` `'` `"` automatically. Empty fields just don't show (no logo means text only).
- The layout is the same for every domain (logo + organization name + email | website + description); only the content and main color differ. Why fields instead of a whole HTML block: the admin input boxes aren't good for multi-line HTML, and there's no way to enter line breaks for the plain text signature; fields escaped by the script are also safer.
- The plain text signature is built from the same fields: `-- ` / organization name / description / `email | https://website`.
- **You must run Reload Lookup Stores after changes** (in the menu near Reload settings; if you can't find it, `docker restart stalwart`, which drops connections for a few seconds). Reload settings doesn't cover this.

About `sig-skip`:
- Matched against the part before the `@` of the envelope sender, case-insensitive. Preferably no spaces; one space on either side of a comma is also recognized, but multiple spaces or tabs aren't. Whole-entry comparison, so `noreply` won't accidentally match `reply` or `noreply.x`.
- To add or remove an account, edit this entry's value and Reload Lookup Stores. No script or rule changes needed.
- It only affects the signature. Nothing else (rate limits, whether the account can send) is affected.

**The seven entries for client.com** (the last one excludes noreply):

| namespace | key | value |
|---|---|---|
| sig-org | client.com | Example Club |
| sig-email | client.com | info@client.com |
| sig-web | client.com | client.com |
| sig-desc | client.com | Example Club is a community organization that brings people together through sport and teamwork. |
| sig-logo | client.com | https://www.client.com/logo.png |
| sig-color | client.com | #1f3b73 |
| sig-skip | client.com | noreply |

**Deployment (web admin)**
1. Back up: screenshot the DATA Stage rules and copy the current script content somewhere.
2. Create each entry from the table above in In-Memory Key-Values, then Reload Lookup Stores.
3. On the system scripts page, create `signature-engine` (all lowercase), paste the full script from the end of this section, set it Active, and save. If saving shows an error, stop there and don't change the rules.
4. DATA Stage → Script: set it up per "Assignment rule" below (generic form), save, Reload settings.
5. Test: in Bulwark send a new message, a reply via the icon, a quick reply (write `Q&A <test>`; it should arrive as plain text with the text signature) and a forward, and send one from an iPhone too. Check the signature's look and position, and that the recipient actually receives it (no bounce). Then send one from `noreply@client.com` (e.g. the WordPress plugin's Send a Test Email) and confirm it has **no** signature.

**Assignment rule** (DATA Stage → Script):

| If | Then |
|---|---|
| `!is_empty(authenticated_as) && key_exists('sig-org', sender_domain)` | `'signature-engine'` |
| else | `false` |

- Meaning: authenticated sending, and the sender domain has an entry in `sig-org`, goes through the signature script. Which domains get a signature is decided entirely by the key-values, so the rule never needs to change.
- This is the only rule. If some domain ever needs its own script, that row must go **above** this one.
- Screenshot before changing anything; if there are already other script rules, merge them rather than overwrite.

**Adding a new domain later**:
1. Add the domain's fields (at least `sig-org`), with the key being the new domain in lowercase, then Reload Lookup Stores. No rule change.
2. Send a new message and a reply from a mailbox on the new domain to check.
- To change a signature: edit the corresponding key-values + Reload Lookup Stores. To disable a domain: delete its `sig-org` + Reload Lookup Stores.
- To exclude a mailbox: add the part before its `@` to the value of the domain's `sig-skip` (comma-separated) + Reload Lookup Stores.

**Rollback**:
- Temporarily disable signatures: change the DATA Stage rule's Then to `false`, Reload settings.
- Go back to the previous script: replace the content of `signature-engine` in Sieve with the version you saved before deploying, Save, Reload settings. **Always copy and save the script before every change.**

**Script notes**:
1. HTML in replies/forwards: 40 quote markers + dash separator lines; the signature goes before the earliest one (see 18.10). HTML messages without a quote get the signature before the last `</body>`.
2. Plain text parts get it at the end. Plain-text-only messages (quick reply) stay plain text and only get the text signature, with no conversion to HTML; see point 7 for why. `& < > ' "` in signature fields are escaped with a `while` loop before going into the HTML signature.
3. Signed or encrypted messages (`multipart/signed`, `multipart/encrypted`, `application/pkcs7-mime`) aren't touched, so the recipient's signature verification doesn't fail (Bulwark has an S/MIME plugin).
4. After rewriting a single-part message, the following headers are **only restored if they're actually gone** (`not exists`). Don't restore unconditionally, or headers are duplicated and Gmail rejects the message: In-Reply-To, References, Reply-To, Disposition-Notification-To, Return-Receipt-To, Importance, X-Priority, Priority, Sensitivity, Content-Language, Sender, Auto-Submitted, User-Agent, X-Mailer.
5. Inline text/HTML parts with a filename are treated as attachments and don't get a signature. An existing `format=flowed` / `delsp=yes` on plain text parts is kept as-is. The logo's alt text is the organization name.
6. Uses Stalwart extensions: `vnd.stalwart.expressions` (`let`, `key_get`), `vnd.stalwart.while` and `regex`, which are only available in system scripts (the trusted interpreter).
7. **Why quick replies aren't converted to HTML**:
   - A mail line is at most 998 bytes; longer lines get force-wrapped by servers along the way, and HTML renders that line break as a space (showing up as "extra spaces in the middle of words").
   - Since Stalwart 1.0, Sieve **encodes automatically** after rewriting the body: if the content has non-ASCII characters (e.g. Chinese) or overlong lines, it uses quoted-printable or base64 (source: `crates/sieve/src/runtime/message/edits.rs`), so new messages, replies and forwards don't get broken.
   - **Exception**: when the replacement content is multipart, it's written as-is without encoding. Turning a quick reply into "plain text + HTML" is exactly that, and a single-line HTML signature gets broken.
   - So the script only does single-part replacements and leaves all encoding to Stalwart. **Don't use `replace :mime` to write multipart content in the script.**
8. **The `sig-skip` exclusion list**: if the part before the envelope sender's `@` (lowercased) is on the domain's list, no signature is added. That part is taken straight from `${1}` of the domain match at the top of the script. In sieve-rs 0.7.3, a `string :contains` key list containing variables only honors the last key, so it's split into separate tests inside `anyof`.

**Testing** (local sieve-rs 0.7.3, CPU limit as Stalwart's default):
- Targeted samples: a second domain (organization name only, containing `& < > ' "`), a domain without signature config (untouched), unauthenticated (untouched), uppercase domain, S/MIME (untouched), inline text file, message forwarded as an attachment, single-part header restore (only one copy), `</body>` position, too many special characters, 60 KB with 2,500 special characters (0.43 s), format=flowed (multipart, single-part, delsp=yes, uppercase Flowed), exclusion list (single, multiple, case, spaces, partial name overlap).
- Test program: a small Rust program using sieve-rs with the expressions/while extensions enabled and the CPU limit set the same as Stalwart (1048576), using a key-value file to emulate `key_get` (one `namespace<TAB>key<TAB>value` per line), running each sample message and comparing the output.
- **Note**: the local sieve-rs 0.7.3 doesn't behave exactly like the newer engine built into Stalwart 1.x on the server (the new engine encodes automatically and keeps headers). For engine behavior, look at `crates/sieve` in Stalwart's main repo. After deploying a change, always send a real message to Gmail and check the source for duplicated headers.
- **Variable scope** (tested with sieve-rs 0.7.3): if a variable's first `set` happens inside an if/while block, reading it outside the block gives an empty value. So the script sets every variable it uses at the top (new variables must be added to that initialization list).
- **Numbers in expressions**: `set :length` produces a string, and `let "x" "a + len"` becomes string concatenation (3 + "5" = "35"); write `a + (len * 1)` instead.

**When the script errors**: Stalwart's docs say that if a system script errors at the DATA stage (including exceeding the CPU limit), the message is still accepted, just without a signature; it isn't rejected. But a non-compliant message that the script "successfully" produces (e.g. duplicated headers) will be rejected by the recipient, so test for real.

**Known, decided not to handle**:
- **In multipart messages, the plain text part's signature still goes at the end** (below the quote in replies). Inserting it before the quote was evaluated and isn't accurate enough: Gmail wraps "On … wrote:" onto two lines; Outlook's plain text uses an underscore separator that differs per language; with inline replies the first `>` is in the middle of the body; and `>` lines the user writes in their own body would be misdetected. A signature in the wrong place looks much worse than one at the end, and the plain text version is rarely displayed, so it stays at the end (bottom-posting is the accepted position anyway).

**Bulwark quick replies don't include the previous message** (by Bulwark's design, source `lib/outgoing/quick-reply.ts`: "The quote isn't part of a quick reply"):
- The thread isn't broken: In-Reply-To/References are present, so the recipient's client files it in the original conversation.
- But it differs from Gmail/Outlook, which include history by default; if the recipient doesn't use threaded view or forwards it to someone else, the context is missing, and it looks less formal for external business mail.
- Convention: use quick reply for short acknowledgements ("got it", "OK"); for external, formal mail that needs context, use the reply icon and the full editor (which includes the history).
- This guide keeps it enabled rather than turning it off for everyone.
- If you want to turn quick reply off later: per user in Bulwark **Settings → Compose → Quick reply** ("Show quick reply box below messages"), which syncs; for everyone: in Bulwark's admin **Locked settings**, set Quick reply to off and lock it.
- History isn't added on the server side (the signature script can't access the original message).

**Full script** (`signature-engine.sieve`):

```sieve
require ["variables", "mime", "foreverypart", "replace", "editheader", "relational", "comparator-i;ascii-numeric", "regex", "vnd.stalwart.expressions", "vnd.stalwart.while"];

# Generic outgoing signature (Stalwart system Sieve script, DATA stage, shared by all domains)
# Signature content is read from In-Memory Key-Values by sender domain (sig-org / sig-email / sig-web / sig-desc / sig-logo / sig-color);
# domains without sig-org are skipped; accounts listed in sig-skip (e.g. client.com → noreply) are skipped too. To add a domain, just add key-values and Reload Lookup Stores; no script change.
# HTML: the signature goes before the reply/forward quote (using each mail client's quote HTML marker, whichever appears earliest);
#       then, before the quote, look for a "dashes + text + dashes" forward/original-message separator line and insert before it if found; otherwise append at the end.
# Plain text: appended at the end. Plain-text-only messages (e.g. quick reply) stay plain text and only get the text signature (no conversion to HTML).
# Note: in sieve-rs a variable must be set in the outer scope first for changes inside an if block to be visible outside, so everything is initialized below.

if allof (not string :is "${env.authenticated_as}" "",
          string :matches "${envelope.from}" "*@*") {
    set :lower "dom" "${2}";
    set :lower "lp" "${1}";
    set "single" "";
    set "head" "";
    set "tail" "";
    set "h_refs" "";
    set "skip" "";
    set "skiplist" "";
    set "h_in_reply_to" "";
    set "h_reply_to" "";
    set "h_disposition_notification_to" "";
    set "h_return_receipt_to" "";
    set "h_importance" "";
    set "h_x_priority" "";
    set "h_priority" "";
    set "h_sensitivity" "";
    set "h_content_language" "";
    set "h_sender" "";
    set "h_auto_submitted" "";
    set "h_user_agent" "";
    set "h_x_mailer" "";
    set "sig" "";
    set "textsig" "";
    set "tp" "";
    set "flowed" "";
    set "delsp" "";
    set "contact_h" "";
    set "contact_t" "";
    set "logo_td" "";
    set "desc_tr" "";
    set "esc_in" "";
    set "esc_out" "";
    set "reflen" "0";
    set "org" "";
    set "org_h" "";
    set "email" "";
    set "email_h" "";
    set "web" "";
    set "web_h" "";
    set "desc" "";
    set "desc_h" "";
    set "logo" "";
    set "logo_h" "";
    set "color" "";
    set "color_h" "";
    let "esc_n" "0";
    let "org" "key_get('sig-org', dom)";
    let "email" "key_get('sig-email', dom)";
    let "web" "key_get('sig-web', dom)";
    let "desc" "key_get('sig-desc', dom)";
    let "logo" "key_get('sig-logo', dom)";
    let "color" "key_get('sig-color', dom)";

    # Exclusion list: In-Memory Key-Values namespace sig-skip, key = domain, value = part before @ of accounts without signature, comma-separated,
    # e.g. noreply,wordpress. Compared with the part before @ of the envelope sender (lp, taken above), case-insensitive. After adding/removing, just Reload Lookup Stores; no script change.
    let "skiplist" "key_get('sig-skip', dom)";
    set :lower "skiplist" ",${skiplist},";
    # One space allowed on either side of a comma. Written as four separate tests: in local sieve-rs 0.7.3, a key list with variables only honors the last key
    if anyof (string :contains "${skiplist}" ",${lp},", string :contains "${skiplist}" ", ${lp},",
              string :contains "${skiplist}" ",${lp} ,", string :contains "${skiplist}" ", ${lp} ,") {
        set "skip" "1";
    }

    # Signed or encrypted messages (S/MIME, PGP/MIME) are left alone: changing the body would break the recipient's signature verification
    if header :mime :contenttype "Content-Type" ["multipart/signed", "multipart/encrypted", "application/pkcs7-mime", "application/x-pkcs7-mime"] {
        set "skip" "1";
    }
    if allof (not string :is "${org}" "", string :is "${skip}" "") {
        # ---- Build the signature (fields are HTML-escaped first) ----
        # org
        set "esc_in" "${org}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '&')" {
            if string :matches "${esc_in}" "*&*" {
                set "esc_out" "${esc_out}${1}&amp;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '<')" {
            if string :matches "${esc_in}" "*<*" {
                set "esc_out" "${esc_out}${1}&lt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '>')" {
            if string :matches "${esc_in}" "*>*" {
                set "esc_out" "${esc_out}${1}&gt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, \"'\")" {
            if string :matches "${esc_in}" "*'*" {
                set "esc_out" "${esc_out}${1}&#39;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '\"')" {
            if string :matches "${esc_in}" "*\"*" {
                set "esc_out" "${esc_out}${1}&quot;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        set "org_h" "${esc_in}";
        # email
        set "esc_in" "${email}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '&')" {
            if string :matches "${esc_in}" "*&*" {
                set "esc_out" "${esc_out}${1}&amp;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '<')" {
            if string :matches "${esc_in}" "*<*" {
                set "esc_out" "${esc_out}${1}&lt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '>')" {
            if string :matches "${esc_in}" "*>*" {
                set "esc_out" "${esc_out}${1}&gt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, \"'\")" {
            if string :matches "${esc_in}" "*'*" {
                set "esc_out" "${esc_out}${1}&#39;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '\"')" {
            if string :matches "${esc_in}" "*\"*" {
                set "esc_out" "${esc_out}${1}&quot;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        set "email_h" "${esc_in}";
        # web
        set "esc_in" "${web}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '&')" {
            if string :matches "${esc_in}" "*&*" {
                set "esc_out" "${esc_out}${1}&amp;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '<')" {
            if string :matches "${esc_in}" "*<*" {
                set "esc_out" "${esc_out}${1}&lt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '>')" {
            if string :matches "${esc_in}" "*>*" {
                set "esc_out" "${esc_out}${1}&gt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, \"'\")" {
            if string :matches "${esc_in}" "*'*" {
                set "esc_out" "${esc_out}${1}&#39;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '\"')" {
            if string :matches "${esc_in}" "*\"*" {
                set "esc_out" "${esc_out}${1}&quot;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        set "web_h" "${esc_in}";
        # desc
        set "esc_in" "${desc}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '&')" {
            if string :matches "${esc_in}" "*&*" {
                set "esc_out" "${esc_out}${1}&amp;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '<')" {
            if string :matches "${esc_in}" "*<*" {
                set "esc_out" "${esc_out}${1}&lt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '>')" {
            if string :matches "${esc_in}" "*>*" {
                set "esc_out" "${esc_out}${1}&gt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, \"'\")" {
            if string :matches "${esc_in}" "*'*" {
                set "esc_out" "${esc_out}${1}&#39;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '\"')" {
            if string :matches "${esc_in}" "*\"*" {
                set "esc_out" "${esc_out}${1}&quot;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        set "desc_h" "${esc_in}";
        # logo
        set "esc_in" "${logo}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '&')" {
            if string :matches "${esc_in}" "*&*" {
                set "esc_out" "${esc_out}${1}&amp;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '<')" {
            if string :matches "${esc_in}" "*<*" {
                set "esc_out" "${esc_out}${1}&lt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '>')" {
            if string :matches "${esc_in}" "*>*" {
                set "esc_out" "${esc_out}${1}&gt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, \"'\")" {
            if string :matches "${esc_in}" "*'*" {
                set "esc_out" "${esc_out}${1}&#39;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '\"')" {
            if string :matches "${esc_in}" "*\"*" {
                set "esc_out" "${esc_out}${1}&quot;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        set "logo_h" "${esc_in}";
        # color
        set "esc_in" "${color}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '&')" {
            if string :matches "${esc_in}" "*&*" {
                set "esc_out" "${esc_out}${1}&amp;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '<')" {
            if string :matches "${esc_in}" "*<*" {
                set "esc_out" "${esc_out}${1}&lt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '>')" {
            if string :matches "${esc_in}" "*>*" {
                set "esc_out" "${esc_out}${1}&gt;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, \"'\")" {
            if string :matches "${esc_in}" "*'*" {
                set "esc_out" "${esc_out}${1}&#39;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        let "esc_n" "0";
        while "contains(esc_in, '\"')" {
            if string :matches "${esc_in}" "*\"*" {
                set "esc_out" "${esc_out}${1}&quot;";
                set "esc_in" "${2}";
            }
            let "esc_n" "esc_n + 1";
        }
        set "esc_in" "${esc_out}${esc_in}";
        set "esc_out" "";
        set "color_h" "${esc_in}";
        if string :is "${color_h}" "" { set "color_h" "#1f3b73"; }
        if not string :is "${email_h}" "" {
            set "contact_h" "<a href='mailto:${email_h}' style='color:#1a5fb4;text-decoration:none'>${email_h}</a>";
            set "contact_t" "${email}";
        }
        if not string :is "${web_h}" "" {
            if not string :is "${contact_h}" "" { set "contact_h" "${contact_h} &nbsp;|&nbsp; "; set "contact_t" "${contact_t} | "; }
            set "contact_h" "${contact_h}<a href='https://${web_h}' style='color:#1a5fb4;text-decoration:none'>${web_h}</a>";
            set "contact_t" "${contact_t}https://${web}";
        }
        if not string :is "${logo_h}" "" {
            set "logo_td" "<td style='vertical-align:middle;padding-right:12px'><img src='${logo_h}' width='56' height='56' alt='${org_h}' style='display:block;border:0'></td>";
        }
        if not string :is "${desc_h}" "" {
            set "desc_tr" "<tr><td style='padding-top:10px;color:#777;font-size:12px;line-height:1.5'>${desc_h}</td></tr>";
        }
        set "sig" "<table cellpadding='0' cellspacing='0' border='0' style='margin-top:18px;font-family:Arial,Helvetica,sans-serif;max-width:560px;border-top:2px solid ${color_h}'><tr><td style='padding-top:12px'><table cellpadding='0' cellspacing='0' border='0'><tr>${logo_td}<td style='vertical-align:middle'><div style='font-weight:bold;color:${color_h};font-size:16px;line-height:1.25'>${org_h}</div><div style='font-size:12px;margin-top:3px'>${contact_h}</div></td></tr></table></td></tr>${desc_tr}</table>";
        set "textsig" "\r\n\r\n-- \r\n${org}";
        if not string :is "${desc}" "" { set "textsig" "${textsig}\r\n${desc}"; }
        if not string :is "${contact_t}" "" { set "textsig" "${textsig}\r\n${contact_t}"; }
        set "textsig" "${textsig}\r\n";

        # The whole message has a single body part (top level is text/plain or text/html, no multipart).
        # When rewriting such a message, the Sieve engine rebuilds the headers and keeps only From/To/Cc/Subject/Date;
        # In-Reply-To, References etc. would be lost (a reply would drop out of its thread), so save them first and restore them at the end.
        # Message-ID gets replaced with a new one (engine limitation; the generated one can't be removed, so the original isn't restored, to avoid two Message-IDs).
        if anyof (not exists "Content-Type", header :mime :type "Content-Type" "text") {
            set "single" "1";
            if header :matches "References" "*" { set "h_refs" "${1}"; }
            if header :matches "In-Reply-To" "*" { set "h_in_reply_to" "${1}"; }
            if header :matches "Reply-To" "*" { set "h_reply_to" "${1}"; }
            if header :matches "Disposition-Notification-To" "*" { set "h_disposition_notification_to" "${1}"; }
            if header :matches "Return-Receipt-To" "*" { set "h_return_receipt_to" "${1}"; }
            if header :matches "Importance" "*" { set "h_importance" "${1}"; }
            if header :matches "X-Priority" "*" { set "h_x_priority" "${1}"; }
            if header :matches "Priority" "*" { set "h_priority" "${1}"; }
            if header :matches "Sensitivity" "*" { set "h_sensitivity" "${1}"; }
            if header :matches "Content-Language" "*" { set "h_content_language" "${1}"; }
            if header :matches "Sender" "*" { set "h_sender" "${1}"; }
            if header :matches "Auto-Submitted" "*" { set "h_auto_submitted" "${1}"; }
            if header :matches "User-Agent" "*" { set "h_user_agent" "${1}"; }
            if header :matches "X-Mailer" "*" { set "h_x_mailer" "${1}"; }
        }

        foreverypart {
            if anyof (header :mime :type :is "Content-Disposition" "attachment",
                           header :mime :param "filename" :matches "Content-Disposition" "?*",
                           header :mime :param "name" :matches "Content-Type" "?*") {
                # Attachments (including inline text/HTML files with a filename) are left alone
            } elsif header :mime :contenttype "Content-Type" "text/plain" {
                # Keep the original format=flowed / delsp parameters (Content-Type is rewritten when the body is rewritten, so they'd be lost otherwise)
                set "tp" "";
                set "flowed" "";
                set "delsp" "";
                if header :mime :param "format" :matches "Content-Type" "*" {
                    set :lower "flowed" "${1}";
                    if string :is "${flowed}" "flowed" { set "tp" "; format=flowed"; } else { set "flowed" ""; }
                }
                if allof (string :is "${flowed}" "flowed", header :mime :param "delsp" :matches "Content-Type" "*") {
                    set :lower "delsp" "${1}";
                    if string :is "${delsp}" "yes" { set "tp" "${tp}; delsp=yes"; } else { set "delsp" ""; }
                }
                # Plain text parts (including plain-text-only quick replies): only append the text signature at the end, stay plain text, no conversion to HTML
                replace :mime "Content-Type: text/plain; charset=utf-8${tp}\r\n\r\n${part.text}${textsig}";
            } elsif header :mime :contenttype "Content-Type" "text/html" {
                # Find where the reply/forward quote starts: check each marker below, and every hit moves the split point earlier;
                # in the end head = content before the earliest marker (what the user wrote), tail = the quoted part starting at that marker.
                # Marker list and sources: see section 18.10 of the guide. Matches HTML structure, independent of UI language.
                set "head" "${part.text}";
                set "tail" "";
                # Bulwark's "On … wrote:" line in replies
                if string :matches "${head}" "*<p data-reply-quote-start*" {
                    set "tail" "<p data-reply-quote-start${2}${tail}";
                    set "head" "${1}";
                }
                # Bulwark quoted/forwarded original
                if string :matches "${head}" "*<div data-quoted-html*" {
                    set "tail" "<div data-quoted-html${2}${tail}";
                    set "head" "${1}";
                }
                # Gmail (incl. gmail_quote_container), K-9/Thunderbird Android, Mailspring (gmail_quote_attribution)
                if string :matches "${head}" "*<div class=\"gmail_quote*" {
                    set "tail" "<div class=\"gmail_quote${2}${tail}";
                    set "head" "${1}";
                }
                # Old Gmail
                if string :matches "${head}" "*<div class=\"gmail_extra\"*" {
                    set "tail" "<div class=\"gmail_extra\"${2}${tail}";
                    set "head" "${1}";
                }
                # Gmail quote header line
                if string :matches "${head}" "*<div dir=\"ltr\" class=\"gmail_attr\"*" {
                    set "tail" "<div dir=\"ltr\" class=\"gmail_attr\"${2}${tail}";
                    set "head" "${1}";
                }
                # Gmail, K-9, Mailspring quote body
                if string :matches "${head}" "*<blockquote class=\"gmail_quote\"*" {
                    set "tail" "<blockquote class=\"gmail_quote\"${2}${tail}";
                    set "head" "${1}";
                }
                # Apple Mail / iPhone, Spark, Thunderbird, FairEmail, Roundcube
                if string :matches "${head}" "*<blockquote type=\"cite\"*" {
                    set "tail" "<blockquote type=\"cite\"${2}${tail}";
                    set "head" "${1}";
                }
                # Spark
                if string :matches "${head}" "*<div name=\"messageReplySection\"*" {
                    set "tail" "<div name=\"messageReplySection\"${2}${tail}";
                    set "head" "${1}";
                }
                # Thunderbird forward (container of inline forwards)
                if string :matches "${head}" "*<div class=\"moz-forward-container\"*" {
                    set "tail" "<div class=\"moz-forward-container\"${2}${tail}";
                    set "head" "${1}";
                }
                # Thunderbird quote header line
                if string :matches "${head}" "*<div class=\"moz-cite-prefix\"*" {
                    set "tail" "<div class=\"moz-cite-prefix\"${2}${tail}";
                    set "head" "${1}";
                }
                # FairEmail
                if string :matches "${head}" "*<div class=\"fairemail_quote\"*" {
                    set "tail" "<div class=\"fairemail_quote\"${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook on the web / new Outlook
                if string :matches "${head}" "*<div id=\"appendonsend\"*" {
                    set "tail" "<div id=\"appendonsend\"${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook on the web / new Outlook / Outlook mobile divider
                if string :matches "${head}" "*<hr style=\"display:inline-block;width:98%\"*" {
                    set "tail" "<hr style=\"display:inline-block;width:98%\"${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook on the web / new / mobile
                if string :matches "${head}" "*<div id=\"divRplyFwdMsg\"*" {
                    set "tail" "<div id=\"divRplyFwdMsg\"${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook mobile, Outlook for Mac
                if string :matches "${head}" "*<div id=\"mail-editor-reference-message-container\"*" {
                    set "tail" "<div id=\"mail-editor-reference-message-container\"${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook desktop (Word engine)
                if string :matches "${head}" "*<div style=\"border:none;border-top:solid #E1E1E1*" {
                    set "tail" "<div style=\"border:none;border-top:solid #E1E1E1${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook desktop (single-quote variant)
                if string :matches "${head}" "*<div style='border:none;border-top:solid #E1E1E1*" {
                    set "tail" "<div style='border:none;border-top:solid #E1E1E1${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook 2007/2010
                if string :matches "${head}" "*<div style=\"border:none;border-top:solid #B5C4DF*" {
                    set "tail" "<div style=\"border:none;border-top:solid #B5C4DF${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook 2007/2010 (single-quote variant)
                if string :matches "${head}" "*<div style='border:none;border-top:solid #B5C4DF*" {
                    set "tail" "<div style='border:none;border-top:solid #B5C4DF${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook desktop (newer variant)
                if string :matches "${head}" "*<div style=\"border:none;border-block-start:solid #E1E1E1*" {
                    set "tail" "<div style=\"border:none;border-block-start:solid #E1E1E1${2}${tail}";
                    set "head" "${1}";
                }
                # K-9 / Thunderbird Android (Outlook-style quote header)
                if string :matches "${head}" "*<div style='font-size:10.0pt;font-family:\"Tahoma\",\"sans-serif\";padding:3.0pt 0in 0in 0in'>*" {
                    set "tail" "<div style='font-size:10.0pt;font-family:\"Tahoma\",\"sans-serif\";padding:3.0pt 0in 0in 0in'>${2}${tail}";
                    set "head" "${1}";
                }
                # Outlook 2003
                if string :matches "${head}" "*<hr size=3 width=\"100%\" align=center tabindex=-1>*" {
                    set "tail" "<hr size=3 width=\"100%\" align=center tabindex=-1>${2}${tail}";
                    set "head" "${1}";
                }
                # Hotmail / Windows Live Mail
                if string :matches "${head}" "*<hr id=\"stopSpelling\">*" {
                    set "tail" "<hr id=\"stopSpelling\">${2}${tail}";
                    set "head" "${1}";
                }
                # Old Outlook Express family
                if string :matches "${head}" "*<hr id=\"replySplit\"*" {
                    set "tail" "<hr id=\"replySplit\"${2}${tail}";
                    set "head" "${1}";
                }
                # Windows 10 Mail
                if string :matches "${head}" "*<div style=\"padding-top: 5px; border-top-color: rgb(229, 229, 229); border-top-width: 1px; border-top-style: solid;\">*" {
                    set "tail" "<div style=\"padding-top: 5px; border-top-color: rgb(229, 229, 229); border-top-width: 1px; border-top-style: solid;\">${2}${tail}";
                    set "head" "${1}";
                }
                # Yahoo
                if string :matches "${head}" "*<div class=\"yahoo_quoted\"*" {
                    set "tail" "<div class=\"yahoo_quoted\"${2}${tail}";
                    set "head" "${1}";
                }
                # Yahoo (unquoted variant)
                if string :matches "${head}" "*<div class=yahoo_quoted*" {
                    set "tail" "<div class=yahoo_quoted${2}${tail}";
                    set "head" "${1}";
                }
                # Yahoo
                if string :matches "${head}" "*<p class=\"yahoo-quoted-begin\"*" {
                    set "tail" "<p class=\"yahoo-quoted-begin\"${2}${tail}";
                    set "head" "${1}";
                }
                # Yahoo iOS
                if string :matches "${head}" "*<blockquote class=\"iosymail\"*" {
                    set "tail" "<blockquote class=\"iosymail\"${2}${tail}";
                    set "head" "${1}";
                }
                # Proton Mail
                if string :matches "${head}" "*<div class=\"protonmail_quote\"*" {
                    set "tail" "<div class=\"protonmail_quote\"${2}${tail}";
                    set "head" "${1}";
                }
                # Proton Mail
                if string :matches "${head}" "*<blockquote class=\"protonmail_quote\"*" {
                    set "tail" "<blockquote class=\"protonmail_quote\"${2}${tail}";
                    set "head" "${1}";
                }
                # Tuta
                if string :matches "${head}" "*<blockquote class=\"tutanota_quote\"*" {
                    set "tail" "<blockquote class=\"tutanota_quote\"${2}${tail}";
                    set "head" "${1}";
                }
                # Zoho
                if string :matches "${head}" "*<div class=\"zmail_extra_hr\"*" {
                    set "tail" "<div class=\"zmail_extra_hr\"${2}${tail}";
                    set "head" "${1}";
                }
                # Zoho
                if string :matches "${head}" "*<div class=\"zmail_extra\"*" {
                    set "tail" "<div class=\"zmail_extra\"${2}${tail}";
                    set "head" "${1}";
                }
                # Zoho
                if string :matches "${head}" "*<div title=\"beforequote:::\"*" {
                    set "tail" "<div title=\"beforequote:::\"${2}${tail}";
                    set "head" "${1}";
                }
                # NetEase 163/126 (before the quote header line)
                if string :matches "${head}" "*<div id=\"divNeteaseMailCard\"*" {
                    set "tail" "<div id=\"divNeteaseMailCard\"${2}${tail}";
                    set "head" "${1}";
                }
                # NetEase 163/126 replies
                if string :matches "${head}" "*<blockquote id=\"isReplyContent\"*" {
                    set "tail" "<blockquote id=\"isReplyContent\"${2}${tail}";
                    set "head" "${1}";
                }
                # NetEase 163/126 forwards
                if string :matches "${head}" "*<div id=\"isForwardContent\"*" {
                    set "tail" "<div id=\"isForwardContent\"${2}${tail}";
                    set "head" "${1}";
                }
                # QQ Mail / Foxmail "------ Original ------"
                if string :matches "${head}" "*<div style=\"font-size: 12px;font-family: Arial Narrow;padding:2px 0 2px 0;\">*" {
                    set "tail" "<div style=\"font-size: 12px;font-family: Arial Narrow;padding:2px 0 2px 0;\">${2}${tail}";
                    set "head" "${1}";
                }
                # GMX / web.de
                if string :matches "${head}" "*<div name=\"quote\"*" {
                    set "tail" "<div name=\"quote\"${2}${tail}";
                    set "head" "${1}";
                }
                # Forward/original-message separator line: a line with only "at least 5 dashes + short text + at least 5 dashes", language-independent.
                # E.g. Bulwark's ---------- Forwarded message ---------- in every language (a forwarded plain text original has no other marker),
                #     Outlook's -----Original Message-----, QQ's ------------------ 原始邮件 ------------------.
                # Only the first one in head (the part before the quote) is used; the signature goes before this line (together with the opening div/p tag wrapping it).
                # There must be non-dash text in the middle, so plain dash lines drawn by the user don't count.
                if string :regex "${head}" "(?s)^(.*?>)((?:<(?:div|p|span|b|strong|font)\\b[^>]*>[ \\t\\r\\n]*)*-{5,}[ \\t]*[^<>\\r\\n \\t-][^<>\\r\\n]{0,80}?-{5,}[ \\t\\r\\n]*<.*)$" {
                    set "tail" "${2}${tail}";
                    set "head" "${1}";
                }
                if string :is "${tail}" "" {
                    # No quote found: a new message, append the signature at the end of the body (before the last </body> if there is one, never outside </html>)
                    if string :regex "${part.text}" "(?s)^(.*)(</body\\s*>.*)$" {
                        replace :mime "Content-Type: text/html; charset=utf-8\r\n\r\n${1}${sig}${2}";
                    } else {
                        replace :mime "Content-Type: text/html; charset=utf-8\r\n\r\n${part.text}${sig}\r\n";
                    }
                } else {
                    replace :mime "Content-Type: text/html; charset=utf-8\r\n\r\n${head}${sig}${tail}";
                }
            }
        }

        # Single-part message: restore headers that were dropped
        if string :is "${single}" "1" {
            # Only restore headers that are "actually gone after rewriting": the Stalwart version on the server keeps them, and restoring unconditionally creates duplicates (Gmail rejects them)
            if allof (not string :is "${h_in_reply_to}" "", not exists "In-Reply-To") { addheader :last "In-Reply-To" "${h_in_reply_to}"; }
            if allof (not string :is "${h_reply_to}" "", not exists "Reply-To") { addheader :last "Reply-To" "${h_reply_to}"; }
            if allof (not string :is "${h_disposition_notification_to}" "", not exists "Disposition-Notification-To") { addheader :last "Disposition-Notification-To" "${h_disposition_notification_to}"; }
            if allof (not string :is "${h_return_receipt_to}" "", not exists "Return-Receipt-To") { addheader :last "Return-Receipt-To" "${h_return_receipt_to}"; }
            if allof (not string :is "${h_importance}" "", not exists "Importance") { addheader :last "Importance" "${h_importance}"; }
            if allof (not string :is "${h_x_priority}" "", not exists "X-Priority") { addheader :last "X-Priority" "${h_x_priority}"; }
            if allof (not string :is "${h_priority}" "", not exists "Priority") { addheader :last "Priority" "${h_priority}"; }
            if allof (not string :is "${h_sensitivity}" "", not exists "Sensitivity") { addheader :last "Sensitivity" "${h_sensitivity}"; }
            if allof (not string :is "${h_content_language}" "", not exists "Content-Language") { addheader :last "Content-Language" "${h_content_language}"; }
            if allof (not string :is "${h_sender}" "", not exists "Sender") { addheader :last "Sender" "${h_sender}"; }
            if allof (not string :is "${h_auto_submitted}" "", not exists "Auto-Submitted") { addheader :last "Auto-Submitted" "${h_auto_submitted}"; }
            if allof (not string :is "${h_user_agent}" "", not exists "User-Agent") { addheader :last "User-Agent" "${h_user_agent}"; }
            if allof (not string :is "${h_x_mailer}" "", not exists "X-Mailer") { addheader :last "X-Mailer" "${h_x_mailer}"; }
            # References that are too long (over 990 characters) get truncated into a broken ID; in that case keep only the direct parent In-Reply-To
            set :length "reflen" "${h_refs}";
            if exists "References" {
                # Still there, no need to restore
            } elsif string :value "gt" :comparator "i;ascii-numeric" "${reflen}" "990" {
                if not string :is "${h_in_reply_to}" "" { addheader :last "References" "${h_in_reply_to}"; }
            } elsif not string :is "${h_refs}" "" {
                addheader :last "References" "${h_refs}";
            }
            if not exists "MIME-Version" { addheader :last "MIME-Version" "1.0"; }
        }
    }
}
```

---

## 19. Step 16: Backups (restic + NAS) and Docker Auto-Updates

### Layout

- **Backup**: daily at 03:30 (server timezone UTC), restic backs up to the local `/var/backups/restic`.
  - What's backed up: `/srv`, `/etc/nginx`, `/root/.acme.sh`, plus the Unbound config (`/etc/unbound`, `/etc/default/unbound`, `/etc/systemd/system/docker.service.d`)
  - Stalwart is briefly stopped during the backup (about 2 seconds in practice) so RocksDB is consistent. Incoming mail is retried automatically by the sender and isn't lost.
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
```bash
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
```

`/usr/local/sbin/srv-update`:
```bash
#!/usr/bin/env bash
set -euo pipefail
for f in /srv/*/compose.yaml; do
  docker compose -f "$f" pull -q
  docker compose -f "$f" up -d --remove-orphans
done
docker image prune -f
```

```bash
chmod 700 /usr/local/sbin/srv-backup /usr/local/sbin/srv-update
```

systemd units:
```bash
cat > /etc/systemd/system/srv-backup.service <<'EOT'
[Unit]
Description=Backup /srv with restic
After=docker.service
[Service]
Type=oneshot
ExecStart=/usr/bin/flock /run/srv-maint.lock /usr/local/sbin/srv-backup
EOT
cat > /etc/systemd/system/srv-backup.timer <<'EOT'
[Unit]
Description=Daily restic backup
[Timer]
OnCalendar=*-*-* 03:30
Persistent=true
[Install]
WantedBy=timers.target
EOT
cat > /etc/systemd/system/srv-update.service <<'EOT'
[Unit]
Description=Update Docker compose stacks in /srv
After=docker.service network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/bin/flock /run/srv-maint.lock /usr/local/sbin/srv-update
EOT
cat > /etc/systemd/system/srv-update.timer <<'EOT'
[Unit]
Description=Weekly Docker image update
[Timer]
OnCalendar=Sun *-*-* 04:30
Persistent=true
[Install]
WantedBy=timers.target
EOT
systemctl daemon-reload
systemctl enable --now srv-backup.timer srv-update.timer

systemctl start srv-backup.service && journalctl -u srv-backup -n 30 --no-pager
restic snapshots
systemctl list-timers 'srv-*'
```

### 19.2 NAS Side (Debian)

**Why not just mirror with `rsync --delete`**: with a single mirror, if the server is compromised and the local repository is deleted or corrupted, the NAS's next pull faithfully deletes and corrupts too, and the backup is gone. So the NAS pulls into a **new dated directory** every day and compares against the previous day with `--link-dest`: unchanged files become hard links (no extra space), only changed files are downloaded. Whatever happens on the server, the older dated directories remain. Also:
- After pulling, it checks first (`config` exists, `restic check` passes). **If the check fails, nothing is rotated and no old directory is deleted**, so you never lose an existing backup.
- The server backs up at 03:30 and the NAS pulls at 04:30. If a pull ever overlaps a prune still running on the server and gets an incomplete repository, `restic check` catches it and the next day's pull tries again.
- Works on plain disks, no btrfs/ZFS snapshots needed.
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
```bash
#!/usr/bin/env bash
# Pull the server's restic repository into a new dated directory every day, hard-linking unchanged files to the previous day; keep KEEP days
set -euo pipefail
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
restic restore latest --target / --include /srv/stalwart
docker compose -f /srv/stalwart/compose.yaml start
# Restore a single file only:
restic restore latest --target /tmp/r --include /etc/nginx/conf.d/mail.example.com.conf
# Restoring Unbound on a new machine (Section 6.2): apt install unbound first, restore the config, then mask unbound-resolvconf
restic restore latest --target / --include /etc/unbound/unbound.conf.d/stalwart.conf --include /etc/default/unbound --include /etc/systemd/system/docker.service.d
systemctl mask --now unbound-resolvconf.service; systemctl daemon-reload; systemctl restart unbound
```

---

## 20. Day-to-Day Operations Cheat Sheet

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
set -a; . /etc/restic/env; set +a; restic snapshots
du -sh /srv /var/backups/restic; df -h /
```

Memory reference (1 GB):
- Measured for the whole stack: used about 570 MiB, available about 380 MiB; of that, Unbound is about 30 MB (cache limits 8 MB + 16 MB) and Bulwark about 156 MiB.
- A few hundred MiB of rarely used pages in swap is normal. Only if available stays very low and swap keeps growing do you need to shrink the RocksDB cache or put a memory limit on Bulwark.

---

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
| 15 | remoteIp in web login logs is always 127.0.0.1 | The log records the IP when the TCP connection is established (won't fix) | Verify with "ban a test IP + request with XFF returns 403", see 15.5 |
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
| 29 | Want per-domain service hostnames for customer domains | Stalwart v1 doesn't support per-domain settings (still not in 1.0.3) | Add customer domains' SRV by hand and serve static autoconfig/autodiscover XML from nginx, see Section 18 |
| 30 | System hostname never got changed | Skipped Section 3 | `bash server-init.sh --only hostname --hostname mta.example.com -y` |
| 31 | Ran a command on the wrong machine (NAS vs server) | Both are Debian with similar prompts | Check whether the prompt says `root@mta` or `root@nas` before running |
| 32 | Logging in at `https://mail.client.com` in a browser fails with `Unable to continue. Client metadata documents are disabled` | Stalwart's web UI (admin, account self-service) only trusts the one hostname in `STALWART_PUBLIC_URL`, and that variable takes only one value | Always log in to the web UI at `https://mail.example.com` (customers too); IMAP/SMTP/JMAP on `mail.client.com` are unaffected. Don't change the public URL and don't enable client metadata documents |
| 33 | The unified signature Sieve script does nothing | Used the nonexistent variable `${env.from}` | Use `${envelope.from}` for the sender and `${env.authenticated_as}` for the logged-in account; in expressions use `sender_domain` and `authenticated_as` |
| 34 | A newly created system Sieve script has no effect | Active is unchecked by default for System scripts | Check Active, then Reload settings (no restart needed) |
| 35 | Spam reports full of `RBL_SPAMHAUS_BLOCKED`, `URIBL_BLOCKED`, `DNSWL_BLOCKED` (0 points) | Blocklists refuse queries from provider shared DNS or public DNS (returning `127.255.255.254` etc.), so blocklist checks aren't working | Local recursive Unbound, with Stalwart's DNS Resolver set to Custom pointing at `127.0.0.1:5335` (Sections 6.2 and 9) |
| 36 | Outbound DANE silently stops working after switching to a custom DNS | Stalwart validates DNSSEC itself and requires at least one server over TCP/TLS; with UDP only it decides DNSSEC is unavailable, logging `cannot validate DNSSEC` | Add one UDP and one TCP entry under Custom; it only checks at startup and on Reload settings, so make docker start after Unbound |
| 37 | Debian's unbound package may change the whole system's DNS | With resolvconf/openresolv installed, `unbound-resolvconf` changes resolv.conf to 127.0.0.1 | `RESOLVCONF=false` + `systemctl mask unbound-resolvconf.service` |

---

## 22. Summary

After these 16 steps you have a complete mail system on a 1 GB VPS:

- **Sends and receives, stays out of spam**: SPF, DKIM, DMARC, MTA-STS, TLS-RPT and DANE all in place, 10/10 on mail-tester; outbound goes through MXroute to borrow its reputation, with direct delivery as the fallback.
- **Easy to use**: webmail (Bulwark), and phone and desktop clients configure themselves from just the address and password; IMAP, POP3, JMAP, calendars and contacts all included.
- **Hosts other people's domains**: each customer domain uses its own `mail.<customer-domain>`, with its own certificate, branding and unified signature, and customers can't see each other's accounts in webmail.
- **Anti-spam that actually works**: a local recursive Unbound resolver, so blocklist queries are no longer refused, plus DNSSEC/DANE support.
- **Hard to lose**: daily encrypted restic snapshots, pulled read-only by the NAS at home with 30 days of history, so you can recover from the NAS even if the server is compromised and the local backup deleted.
- **Light on resources**: about 600 MB of memory for the whole stack in practice; the cheapest 1 GB VPS is enough.

The lessons most worth remembering:

1. **Don't expect a new IP to land in the inbox with direct delivery.** However perfect the config, no reputation means spam; a relay is the least painful way out. Build reputation gradually with Postmaster Tools.
2. **Hostname, PTR, HELO and certificate names must match.** A lot of "mysterious rejections" come from here.
3. **Each side issues its own certificates, only for the names used.** nginx uses acme.sh, Stalwart uses its own ACME, no wildcards, and they never overwrite each other.
4. **The DNS resolver matters.** Public DNS silently disables every blocklist check, and the report only shows `_BLOCKED` with 0 points, which is easy to miss.
5. **Many Stalwart settings only apply after Reload or a restart**, and key-value changes need Reload Lookup Stores. If a change has no effect, first check whether you did this step.
6. **Always test for real after a change**: send a message to Gmail and look at SPF/DKIM/DMARC, `X-Spam-Result` and the headers in the original. That's far more reliable than looking at the admin config.
7. **Back up before you touch anything.** Screenshot or copy before changing scripts or rules, so you can roll back immediately.

When something goes wrong, check the pitfalls in Section 21 first; for routine work see Section 20. Happy self-hosting, and may all your mail land in the inbox!
