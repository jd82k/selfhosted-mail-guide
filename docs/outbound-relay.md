# Outbound Relay and Testing

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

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
  | Over 400 messages/hour | Usually 4xx | Same as above (direct delivery works normally, just with less reputation than MXroute). The rate limits in [16.5](#165-per-sender-sending-rate-limits) keep you under it in normal use |
  | Recipient doesn't exist, message judged as spam | 5xx | Bounced straight back to the sender |
  | Wrong relay account password | 535 | Nothing going through MXroute gets out, **and there's no alert**; you catch it with the log check in Section [21](operations.md#21-day-to-day-operations-cheat-sheet) |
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
  - [ ] In that reply's source, `X-Spam-Result` has no `_BLOCKED` at all (blocklist lookups work, Section [6.2](installation.md#62-local-dns-resolver-unbound-for-stalwart-only)), and real answers like `RCVD_IN_DNSWL_NONE` show up
- [ ] Thunderbird with just address and password detects `mail.example.com` automatically
- [ ] Webmail logs in, sends and receives, and new mail shows up without refreshing the page
- [ ] example.com added to Google Postmaster Tools
- [ ] The next day, reports from Google and others show up under Management › Reports › Inbox › DMARC ([14.1](accounts-and-webmail.md#141-dmarc--tls-report-analysis))

---

[← Accounts and Webmail](accounts-and-webmail.md) | [Contents](../README.md#guide-contents) | [Hosting Customer Domains →](multi-domain.md)
