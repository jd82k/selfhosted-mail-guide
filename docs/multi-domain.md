# Hosting Customer Domains

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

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
- NS isn't Cloudflare: DNS-01 won't work, see [18.9](#189-when-the-customers-dns-isnt-in-your-cloudflare).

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

MX, Stalwart's DKIM and TLS-RPT are published automatically by Stalwart (see [18.6](#186-stalwart-add-the-domain)); everything else is manual.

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

Templates: [`configs/autoconfig/client.com/`](../configs/autoconfig/client.com/). Replace `client.com` with the customer domain in both files.

```bash
mkdir -p /var/www/autoconfig/client.com
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/autoconfig/client.com/config-v1.1.xml -o /var/www/autoconfig/client.com/config-v1.1.xml
nano /var/www/autoconfig/client.com/config-v1.1.xml   # replace the example names with yours
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/autoconfig/client.com/autodiscover.xml -o /var/www/autoconfig/client.com/autodiscover.xml
nano /var/www/autoconfig/client.com/autodiscover.xml   # replace the example names with yours
```

`/etc/nginx/conf.d/mail.client.com.conf`:

> Naming: a customer domain's mail site file is `mail.<domain>.conf` and its certificate directory is `/etc/nginx/ssl/mail.<domain>/` (matching the certificate's first name). That way, if you later host the domain's website on the same machine (e.g. WordPress with `client.com.conf` and `ssl/client.com/`), file names and certificate paths won't collide.

File: [`configs/nginx/conf.d/mail.client.com.conf`](../configs/nginx/conf.d/mail.client.com.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/mail.client.com.conf -o /etc/nginx/conf.d/mail.client.com.conf
nano /etc/nginx/conf.d/mail.client.com.conf   # replace the example names/IPs with yours
```
```bash
nginx -t && systemctl reload nginx
```

**Showing the customer domain on Bulwark's settings page**

Bulwark's "Use your mail in other apps" settings page lists the IMAP, SMTP, CalDAV and CardDAV addresses so users can set up their own phone and desktop apps. Bulwark doesn't make these up: it reads Stalwart's autoconfig at `https://mail.example.com/.well-known/autoconfig/mail/config-v1.1.xml?emailaddress=<signed-in address>` (Bulwark source `lib/mail-client-config.ts`). Stalwart v1 returns the global hostname whatever domain it's asked about, so customers see `mail.example.com`.

The fix: have nginx on `mail.example.com` intercept that request. If the signed-in address's domain has a static XML under `/var/www/autoconfig/` (the one created above), nginx returns it; otherwise the request goes to Stalwart as before. The XML above already contains the CalDAV/CardDAV addresses; without those two blocks, the calendar and contacts rows don't appear on the settings page.

Files: [`configs/nginx/conf.d/01-autoconfig-map.conf`](../configs/nginx/conf.d/01-autoconfig-map.conf) (http level, extracts the domain from the request) and [`configs/nginx/snippets/autoconfig-per-domain.conf`](../configs/nginx/snippets/autoconfig-per-domain.conf) (returns the static file, with a CORS header because Bulwark reads it from `webmail.<domain>`).

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/01-autoconfig-map.conf -o /etc/nginx/conf.d/01-autoconfig-map.conf
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/snippets/autoconfig-per-domain.conf -o /etc/nginx/snippets/autoconfig-per-domain.conf
```

In the 443 server of `mail.example.com.conf` ([Section 10](installation.md#10-step-8-putting-stalwart-behind-nginx)), add this line above `location / {...}`:
```nginx
    include snippets/autoconfig-per-domain.conf;
```

```bash
nginx -t && systemctl reload nginx
# Customer domain → mail.client.com, with access-control-allow-origin: *
curl -si "https://mail.example.com/.well-known/autoconfig/mail/config-v1.1.xml?emailaddress=info%40client.com" | grep -iE 'access-control|hostname|serverURL'
# Main domain → still answered by Stalwart with mail.example.com
curl -s "https://mail.example.com/.well-known/autoconfig/mail/config-v1.1.xml?emailaddress=you%40example.com" | grep hostname
# DAV address reachable (401 means login required, which is correct)
curl -s -o /dev/null -w '%{http_code}\n' https://mail.client.com/dav/cal
```
Then sign in to Bulwark with a customer account and refresh the settings page; every address should be `mail.client.com`. This is a one-time setup: for each new customer domain, placing its static XML is enough.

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

- Accounts: same as Section [14](accounts-and-webmail.md#14-step-12-accounts-and-aliases). Create everyday accounts as needed (e.g. `xxx@client.com`), plus a separate `postmaster@client.com` account with the same aliases as the table in Section [14](accounts-and-webmail.md#14-step-12-accounts-and-aliases): `abuse`, `webmaster`, `hostmaster`, `security`, `administrator`, **plus `admin`** (customer domains have no wizard-created admin account, so you have to reserve it yourself). None of these addresses may be given to the customer's staff.
- **Example accounts** (by purpose, mostly shared/role mailboxes):

  | Account | Purpose | Notes |
  |---|---|---|
  | `info@client.com` | Public shared mailbox | |
  | `billing@client.com` | Payments, invoices | Previously on Gmail; migrated with imapsync, Gmail set to auto-forward to the new address |
  | `team@client.com` | A particular team | Same as above |
  | `noreply@client.com` | Sending from the website (WP Mail SMTP in WordPress), logging in to `mail.client.com:465` | No signature ([18.11](signature.md#1811-the-generic-signature-script-signature-engine-shared-by-all-domains) `sig-skip`) |

  - Migrating from Gmail: use imapsync (create an app password after enabling 2-step verification in Gmail) and keep the originals in Gmail. From Gmail's "All Mail" you only need the unlabeled archived messages (put them in Archive); the rest is already in Inbox and Sent, so lots of crossduplicate skips in imapsync's stats are normal. Afterwards, delete the imapsync directory on the server (including the password files) and revoke the app password.
  - Mail from the first three accounts gets the unified signature from [18.11](signature.md#1811-the-generic-signature-script-signature-engine-shared-by-all-domains) (per domain, not per account; the contact address in the signature is the info@client.com from `sig-email`).
  - DMARC and TLS-RPT reports for customer domains are parsed by Stalwart too and shown under Reports in the admin ([14.1](accounts-and-webmail.md#141-dmarc--tls-report-analysis)).
- **Set a quota on every account**, same as Section [14](accounts-and-webmail.md#14-step-12-accounts-and-aliases) (Quotas → Maximum disk space allocated (bytes)).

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
curl -s -o /dev/null -w '%{http_code}\n' https://mta-sts.client.com/   # 404: no web admin here
```

- Thunderbird with just `xxx@client.com` and the password should detect `mail.client.com` automatically.
- Send to Gmail and confirm it went through MXroute: the `Received: from` of the Gmail hop is an MXroute server (not your server's IP), there's a passing DKIM signature with `s=x`, and SPF, DKIM and DMARC all PASS.

### 18.9 When the Customer's DNS Isn't in Your Cloudflare

- **Stalwart certificate**: switch to HTTP-01. Add `customer-acme.conf` to nginx to forward `/.well-known/acme-challenge/` on port 80 for `mail.<customer-domain>` and similar names to Stalwart's 8080.
- **nginx certificate**: without Cloudflare, dns_cf won't work; use acme.sh's webroot mode (HTTP-01) and list `mail`, `autoconfig`, `autodiscover`, `mta-sts` and `webmail` one by one.
- **All DNS records** are added by the customer by hand, and the customer also has to update the `_mta-sts` TXT record whenever the policy changes.

`/etc/nginx/conf.d/customer-acme.conf` (only add it when needed):

File: [`configs/nginx/conf.d/customer-acme.conf`](../configs/nginx/conf.d/customer-acme.conf). Download it to the server:

```bash
curl -fsSL https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/configs/nginx/conf.d/customer-acme.conf -o /etc/nginx/conf.d/customer-acme.conf
```
Note: once a site file like `mail.client.com.conf` names `mail.<customer-domain>` exactly, nginx prefers that exact name and this regex no longer applies. So for a customer domain that uses HTTP-01, its port 80 server must forward `/.well-known/acme-challenge/` to Stalwart on its own.

---

[← Outbound Relay and Testing](outbound-relay.md) | [Contents](../README.md#guide-contents) | [Server-Side Unified Signature →](signature.md)
