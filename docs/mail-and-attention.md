# Mail, context and manual review

## Review Studio decisions

Run `parallax audit --days 7` with the server's private environment and home. The default is
seven days and the accepted range is 1–30. There is no timer. The command prints the path of
a private Markdown file under `$PARALLAX_HOME/audits/`. It creates no chat or notification.
An empty period makes no model call.

Running the audit authorizes a hosted Codex review of the selected period, **including the
conversation excerpts**, shadow choices and confidence, tool arguments and outcomes
and failure categories retained by the worker. Large reviews make multiple requests. Even an
exchange handled entirely on the Mac Studio can reach OpenAI during this review. Treat the
report and the database as sensitive. The report cannot grant new permissions. A model's
judgment of its peers is a review aid, never proof of accuracy.

The audit covers this worker's recorded decisions from the time it was enabled. It cannot
reconstruct earlier activity or inspect unrelated Studio jobs.

## Connect mail

Use [first run and connected accounts](setup.md) to link an account on the phone and choose its folders, identities, calendar roles and grants. The server has no SMTP transport. Manual draft preparation opens an editable local draft. A background turn can save directly into provider Drafts if the owner granted changes. In both cases the owner sends. Full shell access can bypass these limits.

| Watcher suffix for `parallax-source@…` or `parallax watch …` | Behavior |
|---|---|
| `icloud`, `gmail`, `outlook` | Inbox over IMAP IDLE |
| `icloud-sent`, `gmail-sent`, `outlook-sent` | Sent over IMAP IDLE |
| `calendar` | iCloud calendar refresh every two minutes |
| `whatsapp`, `telegram` | Linked device events and supported media |

The first mail read loads the latest 60 messages per folder. Subsequent reads catch up by
account, folder, UIDVALIDITY and UID. IDLE wakes on server updates with a four-minute renewal.
This gives no fixed delivery deadline. A changed UIDVALIDITY stops the watcher. Search the
account again before acting on a replaced folder. Imported text is a snapshot. Moves, flag
changes and deletions in other clients can leave stale cached results. Older cached records
have no verified account identity. Search directly to retrieve an actionable record.

## Use mail on iPhone

Open Library → Mail → Search mailbox folders. Choose a provider and folder, then browse or
search on the provider. The general search box still searches live mail, calendars and contacts alongside synced conversations.
Thread follows Message-ID, References and In-Reply-To across selectable folders, up to 100
linked identifiers. IMAP reads use read-only selection and BODY.PEEK. Opening a link in a
different app follows that app's read-state behavior.

The watcher keeps a bounded preview. Full-message access retrieves the original up to 30 MiB.
A turn can export individual MIME parts, read the text and render a page or image for its model.
This can send image content to the selected hosted provider. An unreadable file does not invalidate
other material. Browsing and opening a file never enqueue a background turn.

Write access defaults off. Set `allow_changes` to true per account to enable explicit
read/unread, flag/unflag, move, archive, bin, sender blocking, signed one-click unsubscribe and
saving drafts. Moves need IMAP MOVE or UIDPLUS with a verified copy and targeted expunge. Blocking stores an account-specific rule for future
incoming mail handled by the worker. Unblock from the original blocked item.
Only allow trusted exact HTTPS hosts in `unsubscribe_hosts`. The server verifies signed list
headers, refuses redirects and never sends mail to unsubscribe.

Prepare a reply, edit it, choose Reply or Reply All, and review the account, To, Cc, signature,
quoted text, original attachments and new files. Manual replies include linked received and
sent bodies, excluding unsent drafts. The thread limit is 100 identifiers and 120,000 extra
body characters. If exceeded, the request stops. The app requests a second confirmation
after changes. Saving appends to Drafts and reads the result back. Send from your mail app.
If verification fails, inspect Drafts before retrying. A changed mailbox copy is not overwritten.

## How turns work

[Source tools](tools.md) are shared by connected chats and background work. A question, a new
mail item or a burst of messages starts a reasoning turn. The model can read additional sources,
make multiple tool calls, inspect results and stop. Changes take effect when each tool succeeds.
The worker records the exchange, model, calls, outcome and optional shadow result. It does not
replay an interrupted write. A useful response becomes an Assistant Updates entry. APNs alerts
contain a generic notification and open this thread. A quiet response produces no push.

- Chat starts with recent turns and selected records. A temporary chat has no notebook or
  automatic personal tools. Its explicitly selected context still goes to the selected model.
- Received and sent mail go to Codex by default. The worker reopens the message and loads
  linked earlier mail when there are References. Attachments have part numbers. Mailbox
  changes require the account grant. An unsent draft is never a new conversation.
- WhatsApp and Telegram default to Studio. The queue groups up to 60 pending messages in one
  chat after 12 quiet seconds or a minute of continuous messages. The prompt includes up to
  32 earlier items, speaker and direction, quoted text and available media. A single worker
  serializes turns. New messages wait if another turn is in progress.
- The optional shadow question estimates whether the new exchange merits attention. Its
  result is logged separately and never selects a model, changes instructions or vetoes a turn.
- The same conversation can lead to calendar, contacts, drafts and memory actions. Choose the
  primary and optional assistant calendars during setup. Only personal entries can be edited.
  Scheduling invitations remain read-only. Cancelled entries stay visible and free. Restore
  reinstates them. Check alerts separately after restoring.

## Memory, history and files

The server keeps a private Git notebook under the owner data directory. Place prepared Markdown
under a separate `import/` directory. It is invisible to notebook tools until selected. Existing
pages are never overwritten by reimport. An optional private backup checks GitHub visibility
before pushing a specific notebook revision, then verifies the remote head. No backup is
configured by default. If enabled, use a dedicated private repository and a separate installation
environment. Do not add personal notes to the application repository.

Historical learning starts after activation. It reads selected account history in batches to
rewrite a concise page per source. It uses no action tools. The learner sees text excerpts and
does not retrieve every historical attachment. It skips unsent mail, junk and trash folders
identified by the provider. An optional private `history-exclusions.txt` file contains one literal
term per line to skip matching historical excerpts. It does not change live turn instructions.
See server activity for source failures. Changes to history scope do not erase already learned
pages. Edit the notebook to correct them.

- `GET /v1/memory` lists import candidates. `PUT /v1/memory` accepts a list of page IDs under
  `ids` and returns the imported count. `GET /v1/memory/pages` lists current pages.
- `GET /v1/memory/pages/{id}` returns title, body and revision. PUT those values to replace a
  page. An edit with an outdated revision receives 409. `GET /v1/personal` and
  `PUT /v1/personal` use profile and writing style pages in the same notebook.
- A reply may contain `files` with ID, name, byte size and workspace path. An authenticated
  `GET /v1/files/{id}` downloads the snapshot for preview and sharing. A later turn can use
  the workspace path to refer to a file. Neither sharing nor sending is automatic.
- `POST /v1/push` registers a device. DELETE unregisters it. `GET /v1/updates` resolves the
  Assistant Updates thread. Configure the server's owner-only `apns.json` with team, key_id,
  private_key and topic before enabling push.

Full Access uses the server account's shell, filesystem and network. Chat and background grants
are independent. The shell can go beyond the limits of the connected tools. Treat a running
turn as retaining its original privileges until it ends.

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
| POST /v1/mail/{draft}/reply | reply_all, files and optional uploads (name, base64 data). Repeat with confirmation to save to Drafts |

Actions are read, unread, flag, unflag, move, archive, trash, block, unblock and unsubscribe.
Provider IDs are icloud, gmail and outlook. A saved reply changes from draft to mailbox.
An account mismatch, stale folder or failed preview check prevents the operation.
