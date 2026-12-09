# Spam Filter Training

> Part of the [self-hosted mail server guide](../README.md). Example names (`example.com`, `client.com`, `203.0.113.10`, `2001:db8::10`) are placeholders: replace them with your own.

## 20. Spam Filter Training

Stalwart's spam filter has two halves: rules that add points for known signs of spam, and a classifier that learns from your own mail what spam and normal mail (ham) look like. **The classifier does nothing until it has 100 spam and 100 ham samples.** Until then only the rules count, and some spam scores low on rules alone.

A typical example is cold pitches for SEO and web design. They come from real Outlook or Hotmail accounts, so SPF, DKIM and DMARC all pass. The sender puts their own address in To and yours in Bcc. They score 2 to 3 points, the Junk threshold is 5, so they land in the inbox. Raising rule scores to catch them would also catch real mail. A trained classifier learns the wording of these pitches instead.

This part gets the classifier its first samples in one go, from mail the mailbox already holds plus public spam, and then trains it. Do it once the mailbox has received mail for a while: a few hundred normal messages is enough.

### 20.1 How Stalwart Learns

Stalwart turns these mailbox actions into training samples ([Stalwart docs](https://stalw.art/docs/spamfilter/classifier/training/)):

| Action | Sample |
|---|---|
| Moving or copying a message into Junk, or uploading one there | Spam |
| Marking a message as junk (IMAP keyword `$Junk`) | Spam |
| Moving a message out of Junk, except into Trash | Ham |
| Marking a message as not junk (IMAP keyword `$NotJunk`) | Ham |
| Deleting a message, or moving it to Trash | Nothing |

The "Junk" and "Not junk" buttons in mail clients do the same. The script below does these actions in bulk over IMAP, so it needs nothing special on the server.

- The classifier trains **every 12 hours** (Settings → Spam Filter → Classifier → Train Interval) and only once it has 100 of each kind. You can also start a run by hand (Section [20.5](#205-train-now-and-check)).
- Samples are kept **180 days**. A restart or upgrade keeps both the samples and the trained model.
- The model is shared by all accounts on the server, with a per-account part on top. Training it from one busy mailbox helps everyone.

**Where the samples come from:**

- **Ham: the mailbox's own mail.** The classifier has to learn what *your* normal mail looks like: your members, your customers, the services you use. Public collections of normal mail look nothing like it, so they help little. Use the inbox and archive. Leave out Sent and Drafts: that is your own writing, not mail you receive. The messages stay where they are; only a flag is added.
- **Spam: the mailbox's own first.** Mail already in Junk, plus pitches that slipped into the inbox.
- **Not 100 spam messages of your own?** Most people delete spam, so this is common. Top up from [untroubled.org](https://untroubled.org/spam/), where one person publishes all the real spam their trap addresses receive, one archive per month. Use the latest one or two months: spam changes over time. If one kind of spam is your main problem, add a batch of just that kind (Section [20.4](#204-spam-samples-your-own-topped-up-from-a-public-collection)).

### 20.2 Prepare Your Computer

Run the script on your own computer (Linux, macOS, or WSL on Windows), not on the server. It connects to the mailbox over IMAPS (port 993) like any mail client. It needs Python 3 and two packages: `openpyxl` writes and reads the review spreadsheet, `py7zr` unpacks the public spam archives.

```bash
mkdir -p ~/spam-training && cd ~/spam-training
python3 -m venv .venv
.venv/bin/pip install openpyxl py7zr
curl -fsSLO https://raw.githubusercontent.com/jd82k/selfhosted-mail-guide/main/scripts/train-spam.py
```

On Debian or Ubuntu, if `python3 -m venv` fails, run `sudo apt install python3-venv` first.

Every command below needs `--host` (your IMAP server, e.g. `mail.example.com`) and `--user` (the mailbox to train from). The script asks for the mailbox password each time and never stores it. Commands that change the mailbox print what they will do and wait for you to type `yes`.

**Look at the folders first:**

```bash
cd ~/spam-training
.venv/bin/python train-spam.py folders --host mail.example.com --user info@example.com
```

It lists every folder with its message count and role (`\Junk`, `\Trash`, `\Sent`, `\Archive`). Note which folders hold normal received mail: usually `INBOX`, sometimes an `Archive` as well.

### 20.3 Ham Samples: the Mailbox's Own Mail

**1. Scan (changes nothing):**

```bash
.venv/bin/python train-spam.py scan --host mail.example.com --user info@example.com \
  --own example.com --ham-folders INBOX,Archive --sheet review.xlsx
```

- `--own` lists your own domains and addresses, comma-separated. Include old addresses that forward to this mailbox, e.g. `--own example.com,example.org,oldname@gmail.com`.
- It reads only the headers (From, To, Cc, Date, Subject), and marks nothing as read.
- It writes `review.xlsx`, an Excel workbook with one row per message and a proposed **label**:
  - `spam`: a likely cold pitch. The sender uses a free mail service (Gmail, Outlook, Hotmail, Yahoo …) and none of your own addresses is in To or Cc, meaning you were only in Bcc. That is how bulk pitches are sent.
  - `ham`: everything else in the `--ham-folders`.
  - `skip`: left alone. Mail sent from your own addresses, and everything in Junk and Trash.
- It prints how many spam and ham samples that would give.

The proposal is only a first sort so you don't have to label hundreds of messages by hand. **It will be wrong sometimes**, both ways: a member writing from Gmail to themselves with you in Bcc lands in `spam`, and a pitch addressed to you directly stays in `ham`. A pitch left as ham teaches the classifier the wrong thing, so check.

On WSL, write the workbook straight to Windows, e.g. `--sheet /mnt/c/Users/<you>/Downloads/review.xlsx`.

**2. Review in Excel** (LibreOffice Calc works too):

1. Open `review.xlsx`. Spam rows are at the top, then ham, then skip.
2. Read every `spam` row. Change the ones that are not spam to `ham`, or to `skip` if unsure. The label cell has a drop-down.
3. Skim the subjects of the `ham` rows. Change any spam you see to `spam`. Replies you asked for, such as quotes from contractors you contacted, are ham even if they read like pitches.
4. Rows in Junk start as `skip`. Change real spam there to `spam`, and normal mail that was wrongly filed there to `ham`.
5. Leave the other columns alone. Sorting and filtering are fine. Save as Excel Workbook (`.xlsx`).

The workbook holds the senders and subjects of real mail: keep it private, and delete it when you are done.

**3. Apply:**

```bash
.venv/bin/python train-spam.py apply --host mail.example.com --user info@example.com --sheet review.xlsx
```

It shows the counts again, waits for `yes`, then asks for the password. On the server:

- `spam` in the inbox or archive is moved to Junk; `spam` already in Junk is flagged `$Junk`.
- `ham` is flagged `$NotJunk` and stays where it is; `ham` in Junk is moved back to the inbox.
- `skip` is not touched.

If a folder changed in a way that renumbered its messages since the scan, the script skips that folder and says so: run `scan` again and redo the review for it.

### 20.4 Spam Samples: Your Own, Topped Up from a Public Collection

If `apply` gave 100 or more spam samples, skip this section.

**1. Download and unpack the latest month or two** (each month is about 1 MB packed, roughly 1,000 messages). The names are `YYYY-MM.7z`; the list is at <https://untroubled.org/spam/>.

```bash
cd ~/spam-training
mkdir -p download corpus
curl -fsSL -o download/2026-11.7z https://untroubled.org/spam/2026-11.7z
curl -fsSL -o download/2026-10.7z https://untroubled.org/spam/2026-10.7z
.venv/bin/py7zr x download/2026-11.7z corpus
.venv/bin/py7zr x download/2026-10.7z corpus
find corpus -type f | wc -l
```

These are real spam messages: some contain phishing links and malware. Never open them in a mail client or browser; the script only reads them as files and uploads them.

**2. Upload a random selection into Junk:**

```bash
.venv/bin/python train-spam.py add-spam --host mail.example.com --user info@example.com --dir corpus --count 300
```

It picks 300 random messages of at most 200 KB, waits for `yes`, and uploads them into Junk flagged `$Junk`. Before uploading it removes the `Received`, `Return-Path`, `Delivered-To` and `X-…` lines. Those record the collector's own servers, and the classifier should learn from the messages, not "mail that passed through untroubled.org is spam".

**3. Optional: more of the kind that bothers you.** `--match` keeps only messages that mention a regular expression at least twice in the subject and the start of the text. For SEO and web-design pitches:

```bash
.venv/bin/python train-spam.py add-spam --host mail.example.com --user info@example.com --dir corpus --count 200 \
  --match 'SEO|search engine optimi[sz]ation|web ?design|website (design|redesign|development)|digital marketing|google ranking'
```

It prints how many messages matched. One month gives only a dozen or two of any one kind; for more, download more months (the yearly archives `2025.7z` etc. hold a whole year) into `corpus` and run it again.

Every run uploads new copies, so run each step once. A few hundred spam samples is plenty.

### 20.5 Train Now and Check

The next scheduled run (within 12 hours) trains the model. To train right away:

1. In the web admin, create a new task of type **Perform spam filter maintenance operations**.
2. Choose **Retrain the spam classifier with all available samples**. Leave the status as Pending with Due set to now, and save.

`retrain` uses every sample; `train` only those added since the last run, which is the same thing the first time.

Watch it on the server:

```bash
docker logs --since 1h stalwart 2>&1 | grep -E 'spam\.(train|model)' | tail -5
```

- `spam.train-started`, then `spam.train-completed`, then `spam.model-loaded`: the model is in use.
- `spam.model-not-ready`: fewer than 100 samples of one kind. Add more and run the task again.

Check new mail: open the source of a message that arrived **after** training. Its `X-Spam-Result` header should now include a `PROB_SPAM_…` or `PROB_HAM_…` tag, e.g. `PROB_SPAM_HIGH` for a confident spam verdict. `X-Spam-Score` shows the verdict and the total.

To test with a pitch of your own, send it from an address that is **not** in the mailbox's address book (see the pitfalls below).

### 20.6 Day to Day

- **Spam in the inbox:** use the client's "Junk" button or drag it into Junk. Don't just delete it: a deleted message teaches nothing.
- **Normal mail in Junk:** drag it back to the inbox, or use "Not junk".
- Look through Junk once a week for anything misfiled.
- No manual training is needed: the 12-hour runs pick up these corrections.
- After the classifier has been trained, you can empty Junk, including the uploaded public spam. The samples are stored separately and stay for 180 days.
- **Back up the samples** every few months, to train again after a reinstall or on another mail system:

  ```bash
  .venv/bin/python train-spam.py export --host mail.example.com --user info@example.com --ham-folders INBOX,Archive --out samples
  ```

  It saves everything in Junk to `samples/spam/` and every message flagged `$NotJunk` in the ham folders to `samples/ham/`, one `.eml` file each. Run it before emptying Junk. `samples/ham` is your real mail: keep it with your backups, never anywhere public.

### 20.7 Pitfalls

- **Senders in the address book never go to Junk.** If the From address is in one of the recipient's address books and the sender is authenticated, Stalwart files the message in the inbox whatever its score (`X-Spam-Status: No, reason=card-exists`), and may learn it as ham. Replies to a thread you have written in get the same treatment (`reason=trusted-reply`). If a spammer's address got into the address book, delete that entry. Always test with an address that is not in the address book.
- **Test messages: delete them when done.** Dragging a test message into or out of Junk turns it into a sample.
- **Pitches often miss the built-in SEO rule.** Stalwart's `SEO_SPAM` rule needs both the word "SEO" and a sender recognised as free mail. Many pitches miss one of the two, which is why training is the fix and not a rule.
- **Mail forwarded from another mailbox scores higher.** Mail that an old address (e.g. a Gmail account) forwards automatically arrives with an envelope recipient that doesn't match To, and gets `FORGED_RECIPIENTS` (+2). Important notices from banks and similar services can end up in Junk. Either point those services at the new address directly, or add their exact sending domain (the part after `@` in From, e.g. `alert.examplebank.com`, not just `examplebank.com`) under Settings → Spam Filter → Lists → Trusted Domains. A trusted domain that passes DMARC gets `TRUSTED_DOMAIN` (−7).

---

[← Backup and Restore](backup.md) | [Contents](../README.md#guide-contents) | [Operations Cheat Sheet →](operations.md)
