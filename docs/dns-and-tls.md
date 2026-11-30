# DNS and TLS

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

## 11. Step 9: Stalwart Automatic DNS, ACME Certificates, Service Hostnames

### 11.1 DNS Server (Cloudflare)

Create a DNS Server in the admin:
- Type: Cloudflare
- Token: the Cloudflare token from Section [4](installation.md#4-step-2-dns-ptr-cloudflare-token)
- **Initial Propagation Delay: `30000` ms**
  - Stalwart checks through its own DNS resolver whether the TXT record has propagated. If it checks too early, the "not found" answer gets stuck in the negative cache and you get a propagation timeout.
  - This guide uses the local Unbound (Section [6.2](installation.md#62-local-dns-resolver-unbound-for-stalwart-only)), which caches "not found" for only 60 seconds, but keeping this delay is still recommended.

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
    - `srv`: it only publishes 6 records (`_jmap`, `_caldavs`, `_carddavs`, `_imaps`, `_pop3s`, `_submissions`), no `_submission` for 587, and all with priority 0. Done manually instead, see Section [12](#12-step-10-manual-dns-records-examplecom-zone)
    - `spf`: it would write `v=spf1 mx -all`
    - `dmarc`: maintained manually instead
    - `mtaSts`, `autoConfig`, `autoConfigLegacy`, `autoDiscover`: their CNAMEs would point to `mta`; done manually instead, see Section [12](#12-step-10-manual-dns-records-examplecom-zone). `autoConfig` also publishes PACC (`ua-auto-config`, an IETF draft with almost no client support), which we don't use
    - `caa`, `tlsa`
  - Unchecking only stops publishing the DNS records. Stalwart still serves autoconfig, autodiscover and the MTA-STS policy file over HTTP (verify with the curl commands in Section [12](#12-step-10-manual-dns-records-examplecom-zone) afterwards).
- **Report address**: `mailto:postmaster@example.com` (TLS-RPT reports go here, see [14.1](accounts-and-webmail.md#141-dmarc--tls-report-analysis))

### 11.4 Service Hostnames (Advertised Services, in System settings)

Set the hostname of every service (IMAP, POP3, Submission, JMAP, CalDAV, CardDAV, etc.) to **`mail.example.com`**.
- This controls the content of the autoconfig and autodiscover XML that Stalwart serves. Without this change, the XML says `mta.example.com`.
- SRV records are not controlled here; see Section [12](#12-step-10-manual-dns-records-examplecom-zone).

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
| TXT | `_dmarc` | `v=DMARC1; p=reject; rua=mailto:postmaster@example.com` | Every sending path has aligned DKIM; reports go to postmaster (see [14.1](accounts-and-webmail.md#141-dmarc--tls-report-analysis)) |
| CNAME | `autoconfig` | `mail.example.com` | Grey cloud |
| CNAME | `autodiscover` | `mail.example.com` | Grey cloud |
| CNAME | `mta-sts` | `mail.example.com` | Grey cloud |
| TXT | `_mta-sts` | `v=STSv1; id=<policy id>` | See Section [13](#13-step-11-mta-sts-enforce) |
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
curl -s -X POST -H 'Content-Type: text/xml' --data '<?xml version="1.0"?><Autodiscover xmlns="http://schemas.microsoft.com/exchange/autodiscover/outlook/requestschema/2006"><Request><EMailAddress>you@example.com</EMailAddress><AcceptableResponseSchema>http://schemas.microsoft.com/exchange/autodiscover/outlook/responseschema/2006a</AcceptableResponseSchema></Request></Autodiscover>' https://autodiscover.example.com/autodiscover/autodiscover.xml | grep -i -m1 server   # Stalwart answers an empty POST with 400, so send a real request
```

---

## 13. Step 11: MTA-STS (enforce)

Admin **Settings → MTA → Inbound → MTA-STS**:
- Policy Application: **Enforce**
- Max lifetime: **7 days**
- MX Patterns: **leave empty** (it uses the MX from system settings automatically, i.e. `mta.example.com`)

DNS records are maintained by hand (table in Section [12](#12-step-10-manual-dns-records-examplecom-zone)):
- `mta-sts` CNAME → `mail.example.com`
- `_mta-sts` TXT: `v=STSv1; id=<policy id>`
  - The id is any alphanumeric string up to 32 characters; a date-time like `20261126T2100` works well.
  - Receivers only re-download the policy file when they see the id change.
  - **Whenever you change the policy** (mode, mx, max_age), change the id to a new value, and update `_mta-sts` for every customer domain as well.

```bash
curl -s https://mta-sts.example.com/.well-known/mta-sts.txt  # version: STSv1 / mode: enforce / mx: mta.example.com / max_age: 604800
curl -s -o /dev/null -w '%{http_code}\n' https://mta-sts.example.com/   # 404: only the policy file is served
dig +short TXT _mta-sts.example.com                          # "v=STSv1; id=<policy id>"
```

⚠️ With enforce on, receiving mail depends on two certificates staying valid: the `mta.example.com` certificate (renewed automatically by Stalwart) and the nginx certificate for `mta-sts.example.com` (renewed automatically by acme.sh). If either expires, the big providers stop delivering to you.

---

[← Installation](installation.md) | [Contents](../README.md#guide-contents) | [Accounts and Webmail →](accounts-and-webmail.md)
