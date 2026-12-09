#!/usr/bin/env python3
"""Give Stalwart's spam classifier training samples from a mailbox's own mail.

Stalwart records a training sample when a message is moved into Junk or
uploaded there (spam), flagged $Junk (spam), flagged $NotJunk (ham) or moved out
of Junk (ham). This script does those same IMAP actions in bulk.

  folders   list the folders and how many messages each holds
  scan      read only the headers of every message (nothing is marked read) and
            write a spreadsheet with a proposed label per message:
              spam  a cold pitch: sent from a free mail service, and none of
                    your own addresses (--own) is in To or Cc (you were in Bcc)
              ham   everything else in the --ham-folders (default: INBOX)
              skip  leave alone: your own sent mail, and Junk and Trash
            Open the spreadsheet, fix the label column where it is wrong, save.
  apply     act on the reviewed spreadsheet:
              spam in Junk -> flagged $Junk; spam elsewhere -> moved to Junk
              ham in Junk  -> moved to INBOX; ham in Trash -> left alone;
              ham elsewhere -> flagged $NotJunk, stays where it is
  add-spam  upload spam from a public collection (one message per file, e.g.
            https://untroubled.org/spam/) into Junk, flagged $Junk. Received,
            Return-Path, Delivered-To and X- lines are removed first, so the
            classifier learns from the messages, not from the collector's server.
  export    save every sample as a .eml file: all of Junk to spam/, mail flagged
            $NotJunk in the --ham-folders to ham/. Use them to train again after
            a reinstall or on another mail system.

The password is asked for at the prompt and never stored. Needs openpyxl.
"""

import argparse
import getpass
import imaplib
import os
import random
import re
import ssl
import sys
from email import message_from_bytes, policy
from email.header import decode_header, make_header
from email.utils import getaddresses, parseaddr

try:
    from openpyxl import Workbook, load_workbook
    from openpyxl.cell.cell import ILLEGAL_CHARACTERS_RE
    from openpyxl.styles import Font
    from openpyxl.worksheet.datavalidation import DataValidation
except ImportError:
    sys.exit("This script needs openpyxl: see the guide's section 20.2.")

FREEMAIL = {
    "outlook.com", "hotmail.com", "live.com", "msn.com", "gmail.com",
    "googlemail.com", "yahoo.com", "yahoo.in", "yahoo.co.in", "ymail.com",
    "rediffmail.com", "aol.com", "icloud.com", "me.com", "proton.me",
    "protonmail.com", "zoho.com", "zohomail.in", "gmx.com", "mail.com",
    "yandex.com",
}
COLUMNS = ["label", "date", "from", "to", "subject", "folder", "uidvalidity", "uid"]
WIDTHS = [8, 30, 40, 40, 70, 16, 12, 8]
BATCH = 300


def text(value):
    try:
        return str(make_header(decode_header(value or "")))
    except Exception:
        return value or ""


def connect(args):
    conn = imaplib.IMAP4_SSL(args.host, args.port, ssl_context=ssl.create_default_context())
    conn.login(args.user, getpass.getpass(f"Password for {args.user}: "))
    return conn


def all_folders(conn):
    """Return [(name, flags)] for every folder on the server."""
    folders = []
    _, lines = conn.list()
    for raw in lines or []:
        line = raw.decode(errors="replace")
        m = re.match(r'\((?P<flags>[^)]*)\) (?:"[^"]*"|NIL) (?P<name>.+)$', line)
        if m:
            folders.append((m.group("name").strip(), m.group("flags")))
    return folders


def special_folders(conn):
    """Return {'Junk': name, 'Trash': name} from the server's SPECIAL-USE flags."""
    found = {}
    for name, flags in all_folders(conn):
        for role in ("Junk", "Trash"):
            if "\\" + role in flags:
                found[role] = name
    if "Junk" not in found:
        sys.exit("No folder is marked as Junk on the server; stopping.")
    return found


def quote(name):
    return name if name.startswith('"') else '"' + name.replace('"', '\\"') + '"'


def select(conn, folder, readonly):
    status, data = conn.select(quote(folder), readonly=readonly)
    if status != "OK":
        sys.exit(f"Cannot open folder {folder}: {data}")
    _, uv = conn.response("UIDVALIDITY")
    return uv[0].decode() if uv and uv[0] else ""


def check(result):
    status, data = result
    if status != "OK":
        sys.exit(f"Server refused: {data}")


def list_folders(args):
    conn = connect(args)
    for name, flags in all_folders(conn):
        status, data = conn.status(quote(name), "(MESSAGES)")
        count = re.search(rb"MESSAGES (\d+)", data[0]).group(1).decode() if status == "OK" else "?"
        role = " ".join(f for f in flags.split() if f[1:] in ("Junk", "Trash", "Sent", "Drafts", "Archive", "All"))
        print(f"  {count:>6}  {name}  {role}")
    conn.logout()


def ours(args):
    """Your own domains and addresses, from --own."""
    items = {x.strip().lower().lstrip("@") for x in args.own.split(",") if x.strip()}
    if not items:
        sys.exit("Give your own domains and addresses with --own, e.g. --own example.com,old@gmail.com")
    return items


def is_ours(addr, own):
    addr = addr.lower()
    return addr in own or addr.rsplit("@", 1)[-1] in own


def propose(msg, default, own):
    """Proposed label for one message: your own mail is skipped."""
    sender = parseaddr(msg.get("From", ""))[1].lower()
    if is_ours(sender, own):
        return "skip"
    recipients = getaddresses(msg.get_all("To", []) + msg.get_all("Cc", []))
    if sender.rsplit("@", 1)[-1] in FREEMAIL and not any(is_ours(a, own) for _, a in recipients):
        return "spam"
    return default


def cell_text(value):
    """Text Excel will keep as text: no control characters, at most 1000 characters."""
    return ILLEGAL_CHARACTERS_RE.sub("", value)[:1000]


def write_sheet(path, rows):
    wb = Workbook()
    ws = wb.active
    ws.title = "review"
    ws.append(COLUMNS)
    for cell in ws[1]:
        cell.font = Font(bold=True)
    for r in rows:
        ws.append([cell_text(str(r[c])) if c not in ("uid", "uidvalidity") else int(r[c] or 0) for c in COLUMNS])
    for row in ws.iter_rows(min_row=2, max_col=len(COLUMNS) - 2):
        for cell in row:
            cell.data_type = "s"  # a subject starting with "=" stays text, never a formula
    for i, width in enumerate(WIDTHS):
        ws.column_dimensions[chr(ord("A") + i)].width = width
    ws.freeze_panes = "B2"
    ws.auto_filter.ref = ws.dimensions
    choice = DataValidation(type="list", formula1='"spam,ham,skip"', allow_blank=False)
    choice.error = "Use spam, ham or skip."
    ws.add_data_validation(choice)
    choice.add(f"A2:A{len(rows) + 1}")
    wb.save(path)


def read_sheet(path):
    ws = load_workbook(path, read_only=True).active
    rows = ws.iter_rows(values_only=True)
    header = [str(h or "").strip().lower() for h in next(rows)]
    missing = [c for c in COLUMNS if c not in header]
    if missing:
        sys.exit(f"{path} has no column {', '.join(missing)}; scan again.")
    out = []
    for values in rows:
        r = {c: "" if values[header.index(c)] is None else str(values[header.index(c)]).strip()
             for c in COLUMNS}
        r["label"] = r["label"].lower()
        if r["label"] in ("spam", "ham"):
            out.append(r)
    return out


def scan(args):
    own = ours(args)
    conn = connect(args)
    roles = special_folders(conn)
    folders = [(name, "ham") for name in args.ham_folders]
    folders += [(roles[r], "skip") for r in ("Trash", "Junk") if r in roles]
    rows = []
    for folder, default in folders:
        uidvalidity = select(conn, folder, readonly=True)
        _, data = conn.uid("SEARCH", None, "ALL")
        uids = data[0].split()
        for i in range(0, len(uids), BATCH):
            chunk = b",".join(uids[i:i + BATCH]).decode()
            _, items = conn.uid("FETCH", chunk, "(UID BODY.PEEK[HEADER.FIELDS (FROM TO CC DATE SUBJECT)])")
            for item in items:
                if not isinstance(item, tuple):
                    continue
                uid = re.search(rb"UID (\d+)", item[0]).group(1).decode()
                msg = message_from_bytes(item[1])
                rows.append({
                    "folder": folder, "uidvalidity": uidvalidity, "uid": uid,
                    "label": propose(msg, default, own),
                    "date": text(msg.get("Date")), "from": text(msg.get("From")),
                    "to": text(msg.get("To")), "subject": text(msg.get("Subject")),
                })
    conn.logout()
    rows.sort(key=lambda r: (["spam", "ham", "skip"].index(r["label"]), r["folder"]))
    write_sheet(args.sheet, rows)
    report(rows)
    print(f"Wrote {args.sheet}. Spam rows are at the top: check them, fix any label, save.")


def report(rows):
    counts = {}
    for r in rows:
        counts[(r["folder"], r["label"])] = counts.get((r["folder"], r["label"]), 0) + 1
    for (folder, label), n in sorted(counts.items()):
        print(f"  {folder:20} {label:5} {n}")
    spam = sum(n for (_, label), n in counts.items() if label == "spam")
    ham = sum(n for (_, label), n in counts.items() if label == "ham")
    print(f"Spam samples: {spam}   Ham samples: {ham}   (Stalwart needs 100 of each by default)")


def apply(args):
    rows = read_sheet(args.sheet)
    report(rows)
    if input("Type yes to apply these labels on the server: ").strip() != "yes":
        sys.exit("Nothing changed.")
    conn = connect(args)
    roles = special_folders(conn)
    junk, trash = roles["Junk"], roles.get("Trash")
    by_folder = {}
    for r in rows:
        by_folder.setdefault(r["folder"], []).append(r)
    for folder, items in by_folder.items():
        uidvalidity = select(conn, folder, readonly=False)
        if any(r["uidvalidity"] != uidvalidity for r in items):
            print(f"Skipping {folder}: it changed since the scan. Run scan again.")
            continue
        spam = [r["uid"] for r in items if r["label"] == "spam"]
        ham = [r["uid"] for r in items if r["label"] == "ham"]
        for i in range(0, len(spam), BATCH):
            uids = ",".join(spam[i:i + BATCH])
            if folder == junk:
                check(conn.uid("STORE", uids, "+FLAGS", "($Junk)"))
            else:
                check(conn.uid("MOVE", uids, quote(junk)))
        for i in range(0, len(ham), BATCH):
            uids = ",".join(ham[i:i + BATCH])
            if folder == junk:
                check(conn.uid("MOVE", uids, "INBOX"))
            elif folder != trash:
                check(conn.uid("STORE", uids, "+FLAGS", "($NotJunk)"))
        print(f"  {folder}: {len(spam)} spam, {len(ham)} ham done")
    conn.logout()
    print("Done. Stalwart learns from these at its next training run.")


TRACE_HEADERS = re.compile(rb"^(Received|Return-Path|Delivered-To|X-[^:]*):", re.I)


def strip_trace(raw):
    head, sep, body = raw.partition(b"\n\n")
    kept, skipping = [], False
    for line in head.split(b"\n"):
        if line[:1] in (b" ", b"\t"):
            if not skipping:
                kept.append(line)
            continue
        skipping = bool(TRACE_HEADERS.match(line))
        if not skipping:
            kept.append(line)
    return b"\n".join(kept) + sep + body


def matches(path, pattern):
    """True when the subject and start of the text mention the pattern at least twice."""
    with open(path, "rb") as f:
        msg = message_from_bytes(f.read(), policy=policy.default)
    try:
        body = msg.get_body(preferencelist=("plain", "html"))
        words = str(msg["Subject"] or "") + "\n" + (body.get_content() if body else "")[:4000]
    except Exception:
        return False
    return len(pattern.findall(words)) >= 2


def add_spam(args):
    files = [os.path.join(root, name) for root, _, names in os.walk(args.dir) for name in names]
    files = [f for f in files if os.path.getsize(f) <= 200_000]
    if args.match:
        pattern = re.compile(args.match, re.I)
        files = [f for f in files if matches(f, pattern)]
        print(f"{len(files)} messages in {args.dir} match {args.match!r}")
    picked = random.sample(files, min(args.count, len(files)))
    if input(f"Upload {len(picked)} spam messages into Junk? Type yes: ").strip() != "yes":
        sys.exit("Nothing changed.")
    conn = connect(args)
    junk = special_folders(conn)["Junk"]
    for i, path in enumerate(picked, 1):
        with open(path, "rb") as f:
            raw = strip_trace(f.read().replace(b"\r\n", b"\n")).replace(b"\n", b"\r\n")
        check(conn.append(quote(junk), "($Junk)", None, raw))
        if i % 50 == 0:
            print(f"  {i} uploaded")
    conn.logout()
    print(f"Done: {len(picked)} spam samples added to {junk}.")


def export(args):
    conn = connect(args)
    junk = special_folders(conn)["Junk"]
    plan = [(junk, ["ALL"], "spam")] + [(f, ["KEYWORD", "$NotJunk"], "ham") for f in args.ham_folders]
    for label in ("spam", "ham"):
        os.makedirs(os.path.join(args.out, label), exist_ok=True)
    counts = {"spam": 0, "ham": 0}
    for folder, criteria, label in plan:
        select(conn, folder, readonly=True)
        _, data = conn.uid("SEARCH", None, *criteria)
        uids = data[0].split()
        for i in range(0, len(uids), 50):
            _, items = conn.uid("FETCH", b",".join(uids[i:i + 50]).decode(), "(BODY.PEEK[])")
            for item in items:
                if isinstance(item, tuple):
                    counts[label] += 1
                    with open(os.path.join(args.out, label, f"{counts[label]:05d}.eml"), "wb") as f:
                        f.write(item[1])
        print(f"  {folder}: {len(uids)} {label}")
    conn.logout()
    print(f"Saved {counts['spam']} spam and {counts['ham']} ham to {args.out}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["folders", "scan", "apply", "add-spam", "export"])
    p.add_argument("--host", required=True, help="IMAP server name, e.g. mail.example.com")
    p.add_argument("--port", type=int, default=993)
    p.add_argument("--user", required=True, help="the mailbox to train from, e.g. info@example.com")
    p.add_argument("--own", default="", help="scan: your own domains and addresses, comma-separated")
    p.add_argument("--ham-folders", default="INBOX",
                   help="scan, export: comma-separated folders whose mail is normal unless it looks like a cold pitch")
    p.add_argument("--sheet", default="review.xlsx", help="scan, apply: the spreadsheet to write or read")
    p.add_argument("--dir", default="corpus", help="add-spam: folder of spam messages, one per file")
    p.add_argument("--count", type=int, default=300, help="add-spam: how many to upload")
    p.add_argument("--match", help="add-spam: only messages that mention this regular expression twice")
    p.add_argument("--out", default="samples", help="export: folder to write spam/ and ham/ into")
    args = p.parse_args()
    args.ham_folders = [f.strip() for f in args.ham_folders.split(",") if f.strip()]
    {"folders": list_folders, "scan": scan, "apply": apply, "add-spam": add_spam, "export": export}[args.command](args)


if __name__ == "__main__":
    main()
