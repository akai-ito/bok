# Access and background work

Regular chats and the attention worker share [source tools](../server/src/parallax/tools.py).
The server checks each operation against the owner's [grants](setup.md#owner-settings).
Successful actions take effect immediately. Recheck the provider after an uncertain write.

**Full access** gives the model the server user's shell, files and network. Shell commands
can bypass tool limits without another prompt. Chat and background grants are independent.
New live calls inherit the chat grant. End active turns and calls before changing access.

## What can change

| Tool | Scope |
| --- | --- |
| `search_sources`, `open_item`, `mailbox_info` | Search, read or export an attachment to the private workspace. Exported content can reach the chosen model, including a hosted provider |
| `change_mail` | Set read or flagged state, move, archive, trash, block or unblock a sender, or use signed one-click unsubscribe on an allowed HTTPS host |
| `save_draft` | Create a provider draft or threaded reply, including aliases, signatures and attachments. Bok has no mail send tool |
| `calendar_event` | Create, edit, cancel or delete on the selected calendars. External bookings need an additional grant. Invitations stay read-only. Specify occurrence or series for repeats |
| `contact_card` | Create, edit or delete a vCard in the selected address book. Use the previous value to identify repeated fields |

Mail writes require verified account, folder, UID and message identity. A pending reply blocks
moves. Blocking trashes the item and sets an account-specific sender rule. Unsubscribe rejects
redirects. Moves require MOVE or verified copy and targeted expunge. IMAP actions can partially succeed.
Manual replies are reviewed before saving. Check Drafts before retrying failed verification.
Calendar and contact writes check the provider version and read back the change.
Cancellation keeps a free event without alarms. Check alarms separately after restoring.

## What runs automatically

- **Sync.** Inbox and Sent watchers start with 60 messages per folder. A changed UIDVALIDITY
  stops the watcher. Moves, deletions and flags can leave cached results stale. Check live mail
  before acting. Calendar refreshes every two minutes. Telegram resumes by conversation.
  WhatsApp history depends on the linked phone, which can show a notification per batch.
  Older records and downloads never start incoming turns. Missing files retain their status.
- **History.** After activation the learner uses selected excerpts to update a notebook page
  per source, without action tools. Drafts, trash and junk are excluded. Add literal exclusions
  one per line to `history-exclusions.txt`. They apply to historical learning only.
- **New activity.** With background work enabled, mail reviews follow reference headers.
  Messaging turns group up to 60 messages after 12 quiet seconds or one minute of activity,
  with up to 32 earlier messages. The worker serializes turns and never replays interrupted
  writes. Shadow classifications are recorded for comparison only.
- **Updates.** Useful replies reach Assistant Updates. Quiet turns send no alert.
  [Discoveries](contract.md#discoveries) and [practice](contract.md#practice) have separate selection rules.

## Private notebook and audit

Keep the notebook in the private data directory. Imports from `import/` require explicit
selection and leave existing pages intact. [Notebook backup](deploy.md#backups) is optional.

`uv run parallax audit --days 7` in `server/` sends the selected worker records to hosted Codex,
including conversation excerpts, shadow decisions, tool arguments, outcomes and failures,
even for Studio turns. It covers 1–30 days, defaults to seven and runs manually.
Reports stay in `$PARALLAX_HOME/audits/`. Empty periods make no model call.
