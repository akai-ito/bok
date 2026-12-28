# Bok source tools

After setup, chat and background turns use the same Python functions. The model can call
several tools in a turn. A mail trigger can look up a contact and edit an appointment.
A chat message can lead to a mailbox draft. The model chooses the action. The server
checks account permissions, identity, input types and the provider's response.

## Search and open

- **search_sources** takes literal text, an optional source, a page limit and offset.
  By default one request checks each service in parallel. Use mail, calendar, contacts,
  whatsapp, telegram, memory, chat, saved or discovery to narrow it. A list such as
  `source=["memory","calendar"]` looks in just those places concurrently with one
  combined page. Do not mix `all` with a named source. A mail provider or folder
  limits the request to mail and cannot be combined with other named sources. Dates use YYYY-MM-DD, with an exclusive end.
  Results include item IDs and source errors. A failed source says nothing about matches.
- Mail searches query IMAP, including Sent. Drafts require choosing their folder explicitly.
  Reading uses read-only selects and BODY.PEEK. The calendar reads CalDAV, normally from
  90 days ago to 366 days ahead. Contacts queries the selected CardDAV address book.
  Messaging searches the synced history available on this server. The sync field includes
  connection state and last sync time. A stopped watcher or no confirmation within 15 minutes
  produces a warning. A quiet chat can exceed that window while still connected.
- **open_item** reopens an ID. With thread enabled it follows actual email reference
  headers or shows the selected message and earlier messages in the same chat. It includes
  an older linked quote when present. A thread page holds 20 items plus any older quote.
  Without thread, offset counts characters and a page holds up to 16,000 characters.
- For an original mail attachment, pass its part number. For a contact photo use part 0.
  The result contains a workspace-relative path. Text extraction can fail independently
  of exporting the original bytes. The agent can inspect, publish or attach exported files.
- **mailbox_info** lists accounts, configured aliases, change permissions and live folders.

Search stores up to 5,000 recent provider locators for reopening results. The app stores
opened mail for manual actions and retains separate watcher records for background work.
Library search joins provider results with local chats, messaging history and app records.
A text search includes the private Markdown notebook. Use kind=memory to search it alone.
A broad text query ranks exact titles first and shows one leading result per category
(with separate WhatsApp and Telegram leads) before the remaining matches. A blank
query stays chronological. A memory result links to the current page with meta.linked. Open the page before editing to
get its complete text and revision. The phone opens a matched message at that point in the
conversation. Use Latest messages to return to the newest messages in that chat.
It never searches the mail or calendar watcher snapshots. Onboarding separately reads mail
snippets and folder information across selectable folders, excluding drafts, trash and marked
junk. Onboarding history does not enter the incoming work queue.

## Direct actions

- **change_mail** sets read and flagged independently, then applies sender handling and
  at most one destination. Archive and trash resolve to provider folders. An existing
  folder name files the message there. Block moves the message to trash and records an
  account-specific sender rule. Unblock can use a live copy in trash. One-click unsubscribe
  requires a signed list header on an allowed host. There is no general URL request tool here.
- **save_draft** creates a new email from recipient lists and a subject, or takes an original
  email ID for a threaded reply or reply-all. It supports configured aliases, signatures,
  original MIME parts and workspace files. Reopening Drafts verifies content, recipients,
  thread headers and attachment digests. There is no send operation.
- **calendar_event** creates, updates, cancels or deletes entries on the selected primary
  and optional assistant calendars. Supply both endpoints when setting a time. The model
  can infer duration from context. Use an explicit occurrence or series scope for repeats.
  Cancellation retains a visible, free entry without alarms. Externally created bookings
  require the external-edit permission. Invitations carrying organizer or participant
  metadata stay read-only because writing them can notify others.
- **contact_card** creates, updates or deletes a live vCard. Changes use a field and value,
  with an optional type label. A previous value selects one phone, email or other repeated
  field for correction. Empty values remove selected fields. Birthdays can omit the year
  with --MM-DD. Photos come from workspace files. Unrelated vCard properties are retained.

The server checks mailbox account, folder validity, UID and message identity before acting.
A pending local reply must be saved or dismissed before the original moves. The complete
mail download and draft size limit is 30 MiB. Workspace attachments total at most 20 MiB.
For iCloud edits the server checks the current object and version, uses conditional writes
and reads back the result. If a write fails or confirmation is missing, recheck the live
record before retrying. IMAP changes are separate operations and can partially succeed.

## Inspecting a turn on iPhone

The authenticated search route accepts `progressive=true`. It returns newline-delimited
JSON. Every line replaces the requested page and contains `items`, `pending` source names
and `errors`. Only a final empty pending list signifies completion. Keep the query and
page offset fixed until then. The order can change when another source returns. Mail
queries still run against IMAP. iCloud folder work shares up to two additional read-only
sessions in a process. Cancellation stops new work, though an IMAP operation can finish.

`GET /v1/conversations` groups synced messages by chat. Pass `source=WhatsApp` or
`source=Telegram` to limit the list. The combined list joins direct chats only for
one unique pair with the same provider-supplied international phone number. Group,
self and name-only matches stay separate. `GET /v1/conversations/{key}` uses the
returned ID and an optional `before` message ID for earlier pages. Every message
retains its original source. `GET /v1/conversations/search` takes `q`, optional
`source`, `offset` and `limit` and returns matching individual messages.

`GET /v1/messages/{key}/context` returns up to 20 items in the same chat, including the
selection, plus a retained quoted parent when necessary. Optional metadata separates
`speaker`, `sender_phone`, `conversation_phone` and `conversation_username`. A group
title is never a contact match. The contact viewer asks the owner to select a candidate
for name-only or ambiguous matches. Opening a message with a file can return exact
matches or possible visual matches. Neither establishes the original author.

Authenticated `GET /v1/messages/{id}/image` and `GET /v1/conversations/{chat}/photo`
serve JPEG previews from available files and private profile caches. Profile collection
covers up to 128 recent conversations per service daily. A message attachment includes
the selected message, up to 19 previous messages in its chat and its quoted parent when available.
The assistant can retrieve further history with the thread tool.

The linked WhatsApp watcher asks the phone for earlier history within the chosen range.
It requests up to 1,000 messages per chat per batch. WhatsApp can return fewer, limit
access, or show a sync notification on the phone for each batch. A request needs an
actual provider message ID. Continuation positions stay on the private server and are
cleared when disconnecting. A completed pass, including limited conversations,
is remembered across service restarts until the history range changes. Older records are inserted without running new-message
actions. The history status describes message batches. Attachment downloads can still
be incomplete, even for a conversation that has reached the beginning.

`GET /v1/mail/activity` reports whether automatic review is enabled and the latest
30 background mail reviews. Each review has a date, title, source, status and list of
mailbox action summaries. These are recorded outcomes. To check current folder or
flag state, open the provider. Learning from historical mail does not file it.

Tool events can include `detail`, `outcome`, `failed`, `startedAt` (Unix seconds) and
`elapsed` (seconds). Use the latest event per ref. Search and open steps can include `matches` with IDs, titles, short excerpts and source
metadata for opening originals. Shell steps can include up to 4,096 characters of
`command`. Recognised sensitive arguments are withheld. Shell output stays out of
the activity feed. Public progress updates appear under `detail` and collapse into
Activity when the answer arrives. Earlier turns only show what was recorded. After the stream advertises `steerable`, send a text correction as
`POST /v1/turns/{turn}/steer` with a unique `id` and `text`. The response, stream event
`steer` and saved reply include the accepted `steers`. Codex uses the active native turn ID.
Studio incorporates changes at the next response or tool boundary. A `revision` event
replaces provisional output while preserving the same tool history. Completed actions remain in effect.
A queued question waits for the current reply. Regular queues use protected storage on
the phone. Restored questions wait for confirmation after reconciliation with server
history. Temporary questions stay in memory.

## Daily quote

After setup, `GET /v1/quote` chooses a reading for the configured local date on first
request. `POST /v1/quote` requests another. Both return `day`, `text`, `author`, `source`
and a private `reason`. The configured chat model sees saved titles, previous selections
and up to 2,600 characters of the optional Notebook page `topics/daily-reading.md`.
Without a reading guide, it sees the profile and up to four recent opening questions from
different unarchived conversations. The server rejects the last seven authors and repeated
lines. A refresh asks for a different mood and subject. The reason explains the line.
This call has no assistant action tools. Codex can check the public text and consider
a verified public event or anniversary on the first pick of the day. Attribution
is model checked and can be wrong. The server retains the most recent 30 choices and
keeps the prior one when a replacement fails. Saving to Library is a separate action.
Home publishes only the quotation, author and local expiry to a dedicated shared Keychain
group and asks WidgetKit to reload on a new selection. WidgetKit controls display timing.
After midnight, open Bok to pick the new line. The widget has no server credentials.

## Opening results and returning to answers

HTML mail may include `hasHTML` in metadata. Fetching `/v1/mail/{key}/full` can also
return ephemeral `mailBlocks` with native text runs, HTTP(S) links and embedded image
previews. Reading a message does not fetch remote images.

A completed non-temporary chat can send a generic answer-ready alert with the thread
ID in `bok_thread` to the registered device. Foreground readers of that chat see no
banner. Studio names new chats using excerpts from the first exchange. The title
is only replaced while it still matches the initial automatic title. The attach
menu can insert approximate coordinates in an editable draft with one location fix.
