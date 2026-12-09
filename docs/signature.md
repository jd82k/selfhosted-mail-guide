# Server-Side Unified Signature

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

## 18.10–18.11 Server-Side Unified Signature (Optional)

This is an optional add-on to [Hosting Customer Domains](multi-domain.md).

### 18.10 Optional: Server-Side Unified Signature

Use this when a customer wants "every outgoing message from this domain to carry a signature automatically". How it works: a system Sieve script runs at the DATA stage and appends the signature to the body, **and DKIM signing happens after that**, so DKIM isn't affected ([Content rewriting](https://stalw.art/docs/mta/rewrite/content/)). It's the same principle as signatures via Microsoft 365 mail flow rules.

> The script is **the generic `signature-engine` script from [18.11](#1811-the-generic-signature-script-signature-engine-shared-by-all-domains)**; deployment, assignment rule and rollback are all in [18.11](#1811-the-generic-signature-script-signature-engine-shared-by-all-domains). This section covers the signature layout, the quote-marker list and how it was tested.

Signature layout:
- HTML: a dark blue divider on top; first row has the logo (56×56) next to "organization name + email | website", vertically centered; below it the description in small grey text across the full width; max width 560 pixels. Same layout on desktop and mobile, no media queries (poorly supported by mail clients).
- Plain text: starts with the standard signature delimiter `-- ` (two dashes and a space).
- In email you can't make the logo scale with the text height (Gmail/Outlook ignore the relevant styles), so it has a fixed size.

**Notes**
- Variable names: expressions use `sender_domain` and `authenticated_as`; the Sieve script uses `${envelope.from}` and `${env.authenticated_as}`. **There is no `${env.from}`** (see Section [22](troubleshooting.md#22-pitfalls)).
- Don't set a signature in mail clients as well, or you get two. Copies in the Sent folder don't have the signature (it's added when the server sends the message).
- Replies/forwards: in the HTML part, the script looks for each quote marker in the table below and takes the one that **appears earliest**, inserting the signature before it; if there's none, it goes at the end. It matches HTML structure, not text, so the UI language doesn't matter (in Bulwark's Chinese UI that line reads "在 …，… 写道：").
  - How: `head` starts as the whole body, and every marker found moves the split point earlier (`head` = before the marker, `tail` = from the marker on). After checking all markers, `head` is what the user wrote. It's a linear scan with no combinatorial blowup, and adding a marker means adding one block.
  - **Forward separator lines**: after the markers, it looks in `head` for the first line consisting only of "at least 5 dashes + short text + at least 5 dashes" and, if found, inserts the signature before it (together with the opening `<div>`/`<p>` tag wrapping it). Only the dash shape matters, so it's language-independent: Bulwark's forward separator in all 33 UI languages has the `---------- Forwarded message ----------` shape; Outlook's `-----Original Message-----` / `-----Ursprüngliche Nachricht-----`, QQ Mail's `------------------ 原始邮件 ------------------` and mail.ru's `-------- Пересылаемое сообщение --------` do too. There must be non-dash text in the middle; a plain line of dashes drawn by the user doesn't count. It uses the Sieve `regex` extension (supported by Stalwart, already in the script's require).
  - Risk: if the user writes a dash line with text like `----- note -----` in their own body, the signature goes above that line. Rare; accepted.
  - Why before the "On … wrote:" line: clients like Spark start folding from that line, so a signature below it or at the end gets folded into the "history".
- Plain text:
  - If the message has an HTML version, the plain text version gets the text signature at the end (most clients display the HTML).
  - **Plain-text-only messages** (which is how Bulwark's quick reply box at the bottom sends): stay plain text, only the text signature is added, no conversion to HTML (see "Script notes" in [18.11](#1811-the-generic-signature-script-signature-engine-shared-by-all-domains) for why).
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
- The script was generated and tested with the author's local generator and sieve-rs test program (not published with this guide); the test method is described in [18.11](#1811-the-generic-signature-script-signature-engine-shared-by-all-domains).
- Known behavior, not handled: when replying via the reply icon, Bulwark leaves an empty line between the body and the quote, so there's one more blank line above the signature than with quick reply. Delete that line when replying if it bothers you.
- Logo: PNG, 168×168 (3× the 56×56 display size), opaque white background, < 30 KB, uploaded to the customer's website; make sure the URL ends in `.png`. Don't use WebP (old Outlook won't display it). When the recipient blocks external images, the logo spot is empty and the text shows as usual.
- Mail sent from webmail (Bulwark, JMAP) also goes through the DATA stage; confirmed in testing (new messages, replies and quick replies all get the signature).
- To remove it: delete the corresponding entry in the DATA Stage and Reload. The script can stay.

### 18.11 The Generic Signature Script signature-engine (Shared by All Domains)

**Idea**: separate logic from content. All domains share one script, and each domain's signature content lives in Stalwart's In-Memory Key-Values, so adding a domain doesn't mean copying or editing the script. The full script is [`sieve/signature-engine.sieve`](../sieve/signature-engine.sieve).

**Signature fields** (Settings › Lookups › In-Memory Key-Values; namespace = field name, key = lowercase domain, "Glob pattern" unchecked):

| namespace | Content | Required |
|---|---|---|
| `sig-org` | Organization name. Domains without this entry get no signature | Yes |
| `sig-email` | Contact email | No |
| `sig-web` | Website, without `https://` (added to the link automatically) | No |
| `sig-desc` | Description (small grey text) | No |
| `sig-logo` | Logo image URL (PNG, 168×168, see [18.10](#1810-optional-server-side-unified-signature)) | No |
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
3. On the system scripts page, create `signature-engine` (all lowercase), paste the full script from [`sieve/signature-engine.sieve`](../sieve/signature-engine.sieve), set it Active, and save. If saving shows an error, stop there and don't change the rules.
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
1. HTML in replies/forwards: 40 quote markers + dash separator lines; the signature goes before the earliest one (see [18.10](#1810-optional-server-side-unified-signature)). HTML messages without a quote get the signature before the last `</body>`.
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

The script is in [`sieve/signature-engine.sieve`](../sieve/signature-engine.sieve). Open it on GitHub, copy all of it and paste it into the Stalwart admin.

---

[← Hosting Customer Domains](multi-domain.md) | [Contents](../README.md#guide-contents) | [Backup and Restore →](backup.md)
