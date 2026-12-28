# Bok source tools

After setup, chat and background turns use the same Python functions. The model can call
several tools in a turn. A mail trigger can look up a contact and edit an appointment.
A chat message can lead to a mailbox draft. The model chooses the action. The server
checks account permissions, identity, input types and the provider's response.

## Search and open

- **search_sources** takes literal text, an optional source, a page limit and offset.
  Sources are mail, calendar, contacts, whatsapp, telegram or all. A mail provider or
  folder limits the request to mail. Dates use YYYY-MM-DD, with an exclusive end.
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
