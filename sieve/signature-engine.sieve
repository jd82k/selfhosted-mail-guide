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
