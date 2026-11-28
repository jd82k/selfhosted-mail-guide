# Accounts and Webmail

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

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

Gmail, Outlook and others send daily DMARC aggregate reports (XML) and TLS-RPT reports (JSON) to `postmaster@example.com` (the address in the `_dmarc` record from Section [12](dns-and-tls.md#12-step-10-manual-dns-records-examplecom-zone) and in the `_smtp._tls` record published from the Report address in Section [11](dns-and-tls.md#11-step-9-stalwart-automatic-dns-acme-certificates-service-hostnames)). Stalwart parses them itself and **intercepts reports sent to `postmaster@*` by default**, which is why the report address is postmaster rather than a separate `dmarc@` address.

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

Cloudflare: the `webmail` CNAME → `mail.example.com` (grey cloud) was already added in Section [4](installation.md#4-step-2-dns-ptr-cloudflare-token).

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

File: [`configs/bulwark/compose.yaml`](../configs/bulwark/compose.yaml). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/bulwark/compose.yaml -o /srv/bulwark/compose.yaml
nano /srv/bulwark/compose.yaml   # replace the example names/IPs with yours
```

```bash
docker compose up -d
sleep 20; curl -s http://127.0.0.1:3000/api/health; echo  # {"status":"healthy"}
docker stats --no-stream bulwark                          # about 156 MiB in practice
```

### 15.3 nginx: `/etc/nginx/conf.d/webmail.example.com.conf`

Webmail's port 80 is already in `mail.example.com.conf`; only 443 is added here.


File: [`configs/nginx/conf.d/webmail.example.com.conf`](../configs/nginx/conf.d/webmail.example.com.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/webmail.example.com.conf -o /etc/nginx/conf.d/webmail.example.com.conf
nano /etc/nginx/conf.d/webmail.example.com.conf   # replace the example names/IPs with yours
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

[← DNS and TLS](dns-and-tls.md) | [Contents](../README.md#guide-contents) | [Outbound Relay and Testing →](outbound-relay.md)
