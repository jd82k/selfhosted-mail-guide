# Installation

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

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
- **Unbound** is a local recursive DNS resolver used only by Stalwart (blocklist lookups, DNSSEC/DANE). Everything else on the host keeps using the provider's DNS. See Section [6.2](#62-local-dns-resolver-unbound-for-stalwart-only).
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

  Not needed: 8080 (Stalwart admin, bound to 127.0.0.1, proxied by nginx), 3000 (Bulwark, bound to 127.0.0.1), 5335 (Unbound from Section [6.2](#62-local-dns-resolver-unbound-for-stalwart-only), bound to 127.0.0.1). The script allows the SSH port automatically.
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
sed -i '/^worker_processes/a quic_bpf on;' /etc/nginx/nginx.conf
```

`quic_bpf on;` keeps HTTP/3 working when a phone changes network. nginx runs several worker processes and, by default, hands each QUIC packet to one of them by the client's address and port. When a phone's port changes (a new network, or the router forgot an idle connection), packets land on a worker that doesn't know the connection; they're dropped and the phone waits tens of seconds before reconnecting. With `quic_bpf`, packets go by the connection's own ID instead. It needs Linux 5.7 or newer (`uname -r`), works only in `nginx.conf` itself (not in `conf.d/`), and takes effect on restart, not reload.

### `/etc/nginx/conf.d/00-common.conf` (http level, inherited by every site)


File: [`configs/nginx/conf.d/00-common.conf`](../configs/nginx/conf.d/00-common.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/00-common.conf -o /etc/nginx/conf.d/00-common.conf
```

### `/etc/nginx/conf.d/02-compression.conf`

Compresses text (HTML, CSS, JavaScript, JSON, XML, SVG) for every site; nginx.org's `nginx.conf` leaves gzip off.

File: [`configs/nginx/conf.d/02-compression.conf`](../configs/nginx/conf.d/02-compression.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/02-compression.conf -o /etc/nginx/conf.d/02-compression.conf
```

### `/etc/nginx/conf.d/default-server.conf`


File: [`configs/nginx/conf.d/default-server.conf`](../configs/nginx/conf.d/default-server.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/default-server.conf -o /etc/nginx/conf.d/default-server.conf
```

### `/etc/nginx/snippets/acme.conf`


File: [`configs/nginx/snippets/acme.conf`](../configs/nginx/snippets/acme.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/snippets/acme.conf -o /etc/nginx/snippets/acme.conf
```

### `/etc/nginx/snippets/acme-redirect.conf`


File: [`configs/nginx/snippets/acme-redirect.conf`](../configs/nginx/snippets/acme-redirect.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/snippets/acme-redirect.conf -o /etc/nginx/snippets/acme-redirect.conf
```

### `/etc/nginx/snippets/proxy.conf`


File: [`configs/nginx/snippets/proxy.conf`](../configs/nginx/snippets/proxy.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/snippets/proxy.conf -o /etc/nginx/snippets/proxy.conf
```

### `/etc/nginx/snippets/https-headers.conf`


File: [`configs/nginx/snippets/https-headers.conf`](../configs/nginx/snippets/https-headers.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/snippets/https-headers.conf -o /etc/nginx/snippets/https-headers.conf
```

```bash
nginx -t && systemctl enable nginx && systemctl restart nginx
ss -lntup | grep nginx     # TCP 80/443 and UDP 443, on both v4 and v6
nginx -T 2>/dev/null | grep quic_bpf     # quic_bpf on;
```

If `systemctl restart nginx` fails because of `quic_bpf` (an old kernel), remove it and start again: `sed -i '/^quic_bpf on;/d' /etc/nginx/nginx.conf && systemctl start nginx`.

### Cloudflare proxy support (installed, not used)

Nothing in this guide goes through Cloudflare's proxy: every record is grey cloud, and mail names must stay that way, because mail clients and other mail servers connect to this machine directly. These files are only here so a website you add later can use the orange cloud with one line. Installing them changes nothing for existing sites.

- `nginx-cloudflare-ips` downloads Cloudflare's IP ranges and writes `conf.d/cloudflare-geo.conf` and `snippets/cloudflare-realip.conf`, then tests and reloads nginx. If the download looks wrong or `nginx -t` fails, it keeps the old files. A timer runs it every week.
- `snippets/cloudflare-only.conf` is what a site includes to use Cloudflare: it takes the visitor's real IP from Cloudflare and drops any connection that doesn't come from Cloudflare.

Files: [`scripts/nginx-cloudflare-ips.sh`](../scripts/nginx-cloudflare-ips.sh), [`configs/nginx/snippets/cloudflare-only.conf`](../configs/nginx/snippets/cloudflare-only.conf), [`configs/systemd/nginx-cloudflare-ips.service`](../configs/systemd/nginx-cloudflare-ips.service), [`configs/systemd/nginx-cloudflare-ips.timer`](../configs/systemd/nginx-cloudflare-ips.timer). Download them to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/scripts/nginx-cloudflare-ips.sh -o /usr/local/sbin/nginx-cloudflare-ips
chmod 700 /usr/local/sbin/nginx-cloudflare-ips
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/snippets/cloudflare-only.conf -o /etc/nginx/snippets/cloudflare-only.conf
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/systemd/nginx-cloudflare-ips.service -o /etc/systemd/system/nginx-cloudflare-ips.service
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/systemd/nginx-cloudflare-ips.timer -o /etc/systemd/system/nginx-cloudflare-ips.timer
/usr/local/sbin/nginx-cloudflare-ips     # Updated 22 ranges and reloaded nginx
systemctl daemon-reload && systemctl enable --now nginx-cloudflare-ips.timer
nginx -T 2>/dev/null | grep -c set_real_ip_from     # 0: no site uses it yet
```

To put a website behind Cloudflare later: add `include snippets/cloudflare-only.conf;` to each of its `server` blocks (80 and 443), right after `server_name`, then `nginx -t && systemctl reload nginx`, and switch its DNS record to orange cloud. To go back, remove the line before switching to grey cloud, or every visitor will be dropped.

**Rules**:
- Write redirects as a location-level `location / { return 301 ...; }`. **Don't use a server-level `return`**, or the acme location gets skipped.
- Every site's 80 server includes `acme-redirect.conf`; every 443 server includes `acme.conf` and `https-headers.conf`.
- Response headers are never set at the http level (00-common.conf), only inside each site's own server, so they don't affect other sites.
- Only sites proxied by Cloudflare include `cloudflare-only.conf`, in every one of their servers. Never the mail names.

---

## 6. Step 4: Docker and the Local DNS Resolver (Unbound)

### 6.1 Docker

Daemon config: [`configs/docker/daemon.json`](../configs/docker/daemon.json).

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
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/docker/daemon.json -o /etc/docker/daemon.json
systemctl restart docker && docker info | grep -iE 'live restore|logging driver'
# Should show Live Restore Enabled: false, Logging Driver: local
```

**Docker live-restore stays off.** live-restore keeps containers running while Docker restarts or gets a patch release (e.g. 29.9.0 → 29.9.1), but it does not support minor or major upgrades (e.g. 29.9 → 29.10): after such an upgrade, still-running containers may no longer be managed by Docker and have to be stopped and started by hand. Section [3](#3-step-1-system-initialization-server-initsh) set `--auto-update all`, so Docker gets upgraded to new minor versions automatically, which is why it stays off. With it off, an upgrade stops the containers first and brings them back according to their restart policy; every compose file in this guide has `restart: unless-stopped`. If you enabled it before, turn it off with `bash server-init.sh --only docker --live-restore no -y` (reload only, containers aren't restarted).

### 6.2 Local DNS Resolver: Unbound (for Stalwart Only)

**Why**: Stalwart's anti-spam queries blocklists such as Spamhaus, URIBL and DNSWL. Blocklist operators rate-limit by query source, and **queries through public resolvers (8.8.8.8, 1.1.1.1, etc.) or a VPS provider's shared resolvers are refused**, returning codes like `127.255.255.254`. When that happens, the spam report shows tags ending in `_BLOCKED` such as `RBL_SPAMHAUS_BLOCKED`, `URIBL_BLOCKED` and `DNSWL_BLOCKED` (scored 0), which means none of the blocklist checks are working. Stalwart's official recommendation is to run a local recursive resolver that asks each blocklist's authoritative servers directly. References: [Stalwart DNSBL](https://stalw.art/docs/spamfilter/dnsbl/), [Stalwart DNS resolver](https://stalw.art/docs/server/dns/resolver/).

**Design**:
- Unbound is installed on the host from the official Debian package. There is no official Unbound Docker image and third-party images lag behind; the Debian package is maintained by the security team and is covered by the automatic updates from Section [3](#3-step-1-system-initialization-server-initsh).
- It listens only on `127.0.0.1:5335` and leaves the host's `/etc/resolv.conf` alone, so everything else on the host keeps using the provider's DNS. Only Stalwart points to it, in its admin (set at first login in Section [9](#9-step-7-fixes-after-first-login-listeners-logging-public-url-local-dns-resolver)).
- Stalwart uses host networking, so 127.0.0.1 inside the container is the host.

**Pitfalls to avoid**:
| Pitfall | Fix |
|---|---|
| The Debian package's `unbound-resolvconf` switches the whole system's DNS to 127.0.0.1 if resolvconf/openresolv is installed | Set `RESOLVCONF=false` and mask that service |
| Stalwart validates DNSSEC itself and requires at least one DNS server over TCP or TLS; otherwise it decides DNSSEC is unavailable and **silently disables outbound DANE** | Add one UDP and one TCP entry in Stalwart (Section [9](#9-step-7-fixes-after-first-login-listeners-logging-public-url-local-dns-resolver)) |
| Stalwart only checks DNSSEC at startup and on Reload settings. If Docker starts before Unbound at boot, the check fails and DANE stays off until the next reload or restart | Make docker.service start after Unbound |
| ACME (DNS-01) checks through the resolver whether the TXT record is live; "not found" gets cached (up to 1 hour by default in Unbound) and renewal times out | `cache-max-negative-ttl: 60` |
| Many Unbound tutorials enable `serve-expired` and set `cache-min-ttl`, which makes blocklist lookups use stale results | Enable neither |
| Only 1 GB of RAM | 1 thread, 8 MB / 16 MB cache, about 30 MB actual usage |

The firewall from Section [3](#3-step-1-system-initialization-server-initsh) already allows loopback and return traffic, and outbound is open, so Unbound needs no firewall changes.

**Check first**:
```bash
ss -lntup | grep -E ':53 |:5335 '                       # should print nothing (ports free)
ls -l /etc/resolv.conf; cat /etc/resolv.conf            # note the current DNS; it should stay the same afterwards
dpkg -l resolvconf openresolv 2>/dev/null | grep ^ii    # fine if installed; its hook is disabled below
apt-cache policy unbound | head -3                      # should be 1.26.x on Debian 13
```

Config file: [`configs/unbound/stalwart.conf`](../configs/unbound/stalwart.conf).

**Install and configure**:
```bash
# 1. Put the config in place first (the package starts with it right away on install)
mkdir -p /etc/unbound/unbound.conf.d
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/unbound/stalwart.conf -o /etc/unbound/unbound.conf.d/stalwart.conf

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

Stalwart isn't deployed yet. Its side of this is done together with the other settings at first login in Section [9](#9-step-7-fixes-after-first-login-listeners-logging-public-url-local-dns-resolver), so it uses Unbound from the start.

**Related files** (already covered by the backups in Section [19](backup.md#19-step-16-backups-restic--nas-and-docker-auto-updates)):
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
- Stalwart's certificate SAN is `mta`, `mail` (see Section [11](dns-and-tls.md#11-step-9-stalwart-automatic-dns-acme-certificates-service-hostnames)), so both sides use `_acme-challenge.mail.example.com`. Each side only adds and removes its own TXT values and their renewal times differ, so normally there is no conflict.

---

## 8. Step 6: Deploying Stalwart (compose and Setup Wizard)

### `/srv/stalwart/compose.yaml`


File: [`configs/stalwart/compose.yaml`](../configs/stalwart/compose.yaml). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/stalwart/compose.yaml -o /srv/stalwart/compose.yaml
nano /srv/stalwart/compose.yaml   # replace the example names/IPs with yours
```

The image tag is `latest`, the newest Stalwart release. Once `srv-update.timer` is enabled ([Backup](backup.md)), Stalwart is upgraded automatically every Sunday at 04:30, about an hour after the daily 03:30 backup. This is a deliberate trade-off: you get fixes without doing anything, but a broken or breaking release can be installed without warning. A new major version may change the data format and can't be rolled back by just switching tags; recovery means restoring `/srv/stalwart` from the backup taken before the upgrade. Watch the [release notes](https://github.com/stalwartlabs/stalwart/releases) and check the mail server on Sunday mornings. If you'd rather stay on one major version, use `stalwartlabs/stalwart:v1`.

```bash
mkdir -p /srv/stalwart/etc /srv/stalwart/data
cd /srv/stalwart && docker compose pull
docker run --rm --entrypoint id stalwartlabs/stalwart:latest  # if it's not root, chown the dirs to its uid:gid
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
3. **Settings → Network → DNS → DNS Resolver**: use the Unbound installed in Section [6.2](#62-local-dns-resolver-unbound-for-stalwart-only) (the default System uses the provider's DNS, and blocklist lookups get refused).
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

If the DNSSEC grep prints something (`The configured DNS resolver cannot validate DNSSEC. DANE has been disabled to avoid deferring mail.`), the DNS Resolver isn't set up right: check that the TCP entry exists and EDNS is on, fix it, then Reload settings. Whether the blocklists work can be checked once mail is flowing, in the tests in Section [17](outbound-relay.md#17-step-15-test-checklist) (`X-Spam-Result` should contain no `_BLOCKED`).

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


File: [`configs/nginx/conf.d/mail.example.com.conf`](../configs/nginx/conf.d/mail.example.com.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/mail.example.com.conf -o /etc/nginx/conf.d/mail.example.com.conf
nano /etc/nginx/conf.d/mail.example.com.conf   # replace the example names/IPs with yours
```

```bash
nginx -t && systemctl reload nginx
curl -s https://mail.example.com/.well-known/openid-configuration | head -c 300   # every URL in it should be https://mail.example.com
curl -s -o /dev/null -w '%{http_code}\n' https://mta-sts.example.com/            # 404: no web admin on the autoconfig / autodiscover / mta-sts names
```

`mail.example.com` passes everything to Stalwart. `autoconfig`, `autodiscover` and `mta-sts` get a server of their own that passes only the client-setup files and the MTA-STS policy, and returns 404 for anything else. Proxying the whole site there would show the web admin on those names too. The MTA-STS policy must stay reachable over HTTPS: sending servers fetch it from `https://mta-sts.example.com/.well-known/mta-sts.txt`.

From now on, log in via **`https://mail.example.com/admin`**.

---

[← Overview](../README.md) | [Contents](../README.md#guide-contents) | [DNS and TLS →](dns-and-tls.md)
