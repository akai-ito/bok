# Mail, context and manual review

## Review Studio decisions

Run `parallax audit --days 7` with the server's private environment and home. The default is
seven days and the accepted range is 1–30. There is no timer. The command prints the path of
a private Markdown file under `$PARALLAX_HOME/audits/`. It creates no chat or notification.
An empty period makes no model call.

Running the audit authorizes a hosted Codex review of the selected period, **including the
conversation excerpts**, classifier choices and confidence, proposals, action outcomes, timing
and failure categories retained by the worker. Large reviews make multiple requests. Even an
exchange handled entirely on the Mac Studio can reach OpenAI during this review. Treat the
report and the database as sensitive. The report cannot grant new permissions. A model's
judgment of its peers is a review aid, never proof of accuracy.

The audit covers this worker's recorded decisions from the time it was enabled. It cannot
reconstruct earlier activity or inspect unrelated Studio jobs.

## Connect mail

Run `uv sync --frozen` in the server directory and update both ends together. Store private
JSON files in the data directory, outside Git, mode 0600. Each provider supports one account.

- `icloud.json` needs `apple_id` (the mail address), `app_password` and `timezone`.
- `gmail.json` needs `address` and a Google `app_password` for an account that permits them.
- `outlook.json` needs `address`, `client_id` and a delegated Microsoft personal-account
  `refresh_token` with `https://outlook.office.com/IMAP.AccessAsUser.All offline_access`.
  Enable IMAP in Outlook. Bok refreshes the OAuth token under a file lock. Interactive Microsoft
  enrollment is not included. Never paste credentials into chat, a command line or a report.

The service connects to each provider's fixed IMAP host over TLS. `folders` can specify exact
names for `sent`, `archive`, `drafts` and `trash` when the provider does not declare a unique
special folder. Use the actual folder names shown in Search mailbox folders. Add any permitted
From addresses to `aliases` and specify `signatures` as an object keyed by sending address.
The first configured identity addressed by the message is used for replies.

**Upgrade change.** The old `watch icloud` combined Mail and Calendar. The new command watches
Inbox only. Calendar needs its own `watch calendar` process. Deploy the new processes together.
Do not run two watchers for the same folder. For a single refresh, `sync icloud`, `sync gmail`
or `sync outlook` reads both mail folders. `sync calendar` reads the calendar independently.

| Watcher suffix for `parallax-source@…` or `parallax watch …` | Behavior |
|---|---|
| `icloud`, `gmail`, `outlook` | Inbox over IMAP IDLE |
| `icloud-sent`, `gmail-sent`, `outlook-sent` | Sent over IMAP IDLE |
| `calendar` | iCloud calendar refresh every two minutes |
| `whatsapp`, `telegram` | Linked device text events |

The first mail read loads the latest 60 messages per folder. Subsequent reads catch up by
account, folder, UIDVALIDITY and UID. IDLE wakes on server updates with a four-minute renewal.
This gives no fixed delivery deadline. A changed UIDVALIDITY stops the watcher. Search the
account again before acting on a replaced folder. Imported text is a snapshot. Moves, flag
changes and deletions in other clients can leave stale cached results. Older cached records
have no verified account identity. Search directly to retrieve an actionable record.

## Use mail on iPhone

Open Library → Mail → Search mailbox folders. Choose a provider and folder, then browse or
search on the provider. The general search box still searches the local index across sources.
Thread follows Message-ID, References and In-Reply-To across selectable folders, up to 100
linked identifiers. Mailbox reads use read-only selection and BODY.PEEK. Opening an original
in another app is subject to that app's read-state behavior.

The phone can preview PDF text, pictures, plain text and invitation details. The first
256 KiB of each message is imported, with 16,000 body characters retained. Complete messages
with up to 12,000 sender and body characters can be used for assisted drafts. Use Download full
message when an attachment pushes a short email over the preview limit. This and file
previews retrieve the exact original up to 30 MiB. There is no OCR or image understanding in the worker.
Provider search and previews do not themselves enqueue automation.

Write access defaults off. Set `allow_changes` to true per account to enable explicit
read/unread, flag/unflag, move, archive, bin, sender blocking, signed one-click unsubscribe and
saving drafts. Move requires IMAP MOVE. Blocking stores an account-specific rule for future
incoming mail handled by the worker. Unblock from the original blocked item.
Only allow trusted exact HTTPS hosts in `unsubscribe_hosts`. The server verifies signed list
headers, refuses redirects and never sends mail to unsubscribe.

Prepare a reply, edit it, choose Reply or Reply All, and review the account, To, Cc, signature,
quoted plain text and selected original attachments. The app requests a second confirmation
after changes. Saving appends to Drafts and reads the result back. Send from your mail app.
If verification fails, inspect Drafts before retrying. A changed mailbox copy is not overwritten.

## Enable context processing separately

The API does not start watchers or inference. Run one `parallax attend` with
`PARALLAX_TIMEZONE` set to the owner's IANA time zone and `PARALLAX_STUDIO` set to the
private Ollama service. A signed-in Codex account is needed for escalations and manual reviews.
The packaged unit is opt-in. The first start enables queueing for subsequent live imports.
Stopping the process pauses processing. New inputs can queue during downtime. Startup history,
manual browsing and the initial mailbox snapshot do not trigger old commitments.

- The Studio classifier receives the current message, direction, timestamps and earlier
  messages. Messaging context uses up to 16 prior messages from the same conversation plus
  an available older reply target. Mail follows reply headers. Available attached PDF text
  and calendar invitations can enter the decision. Inputs are bounded excerpts.
- Simple decisions go to local Qwen. A confident no-action classification ends there.
  High stakes, complexity or any classification below 0.80 routes to hosted Codex.
  Background requests disable web search. The worker never sends a message.
- WhatsApp and Telegram text may go to either model for calendar and contact evaluation.
  Normal chat attachments still exclude these sources. Live message edits can be reconsidered.
  Removed messages can leave earlier decision excerpts in the private database.
- Proposed changes require supporting text. Review items and prepared drafts appear in the
  **Assistant Updates** chat. A review entry describes a proposal. It is not an approval button.
  There is no APNs delivery from this worker.
- The first version keeps decision records in the server database. Errors stop the worker.
  On restart, unfinished classification resumes. If an action may have started, Assistant Updates
  flags the interruption for review. Check the account before taking further action.

Set the following options explicitly for automatic writes. Confidence thresholds are initial
engineering choices, not calibrated probabilities. Validate with review-only operation first.

- Mail needs both `allow_changes` and `auto_triage`. The classifier and proposed action must
  agree with confidence at least 0.95 on routine incoming mail. `filing_folders` limits automatic
  filing. `auto_lists` additionally allows blocking and verified one-click unsubscribe.
- Calendar needs `auto_calendar` and a private writable iCloud CalDAV `calendar_url` ending
  in a slash. Only confirmed proposals with high classifier confidence can write. Changes and
  cancellations require an exact previous time, the same source conversation and an unchanged
  Bok-created event. Invitations and recurring series remain for review.
- Contacts need `auto_contacts` and a private iCloud CardDAV `addressbook_url` ending in a slash.
  The worker can fill an empty birthday, phone, email, company, job, nickname or website on a
  single exact full-name match. Existing values and pictures are preserved. Unknown birthday
  years are omitted. Use the native iPhone contact editor for other changes.

## Mail API

All calls use the existing owner bearer key. POST bodies are JSON. Empty bodies below mean
an empty object. Provider operations can take longer than local browsing.

| Method and path | Request and result |
|---|---|
| GET /v1/mail/accounts | Configured provider IDs and display names |
| POST /v1/mail/folders?provider=… | Empty body. Selectable folders |
| POST /v1/mail/search | provider, folder, text and optional before (last result ID). Up to 30 records |
| POST /v1/mail/{id}/thread | Empty body. Related records in date order |
| POST /v1/mail/{id}/full | Empty body. Reparse a preview from the verified original |
| POST /v1/mail/{id}/files | Empty body. Attachment part numbers, names and MIME types |
| POST /v1/mail/{id}/files/{part} | Empty body. Text or base64 JPEG preview when supported |
| POST /v1/mail/{id}/action | action and optional destination. Returns the updated record |
| POST /v1/mail/{draft}/reply | reply_all and files. Repeat with confirmation to save to Drafts |

Actions are read, unread, flag, unflag, move, archive, trash, block, unblock and unsubscribe.
Provider IDs are icloud, gmail and outlook. A saved reply changes from draft to mailbox.
An account mismatch, stale folder or failed preview check prevents the operation.
