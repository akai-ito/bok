# How Bok stores data

Start with [schema.py](../server/src/parallax/database/schema.py). SQLAlchemy Core
describes the tables, relationships and indexes. The file and settings tables live
beside their access functions and register with the same metadata. Alembic records
what actually ran in each database. Application queries use parameterised SQL on a
SQLite connection from that engine.

## Follow one action

1. Opening Home asks [quotes.py](../server/src/parallax/quotes.py) for today's selection.
   [The history query](../server/src/parallax/database/quotes.py) reads up to 30 recent
   choices for the prompt. Asking for another appends a row, even on the same day.
   The selection order breaks ties. Earlier selections remain addressable by ID.
2. Saving that quote creates a unique reference in
   [saved_items](../server/src/parallax/database/saved.py). The same request twice
   returns the original save. Saving an article or a completed reply works the same way.
3. The read-only `saved_library` view resolves titles, bodies and attribution. A refreshed
   article therefore updates everywhere. The `library` view combines results from different
   tables for search. Both views are defined in the
   [baseline revision](../server/src/parallax/migrations/versions/0001_initial_schema.py).
4. Deleting a [chat](../server/src/parallax/database/chats.py) detaches only the saved
   replies into snapshots before deleting the thread, all in the same transaction.
   Saved files have their own links. A failed transaction preserves the original links.
   Standalone notes already own their text. Removing a bookmark keeps its source.

## Where to look

| Question | Owner |
| --- | --- |
| What should follow a new phone? | [Settings](../server/src/parallax/database/settings.py) groups personal names and time zone, permissions, automation, learning and setup. Each row holds a small Pydantic-validated document. Credentials and connector sessions stay in private files. |
| Why did this task use that model? | [Task policies](../server/src/parallax/models/preferences.py) supply defaults and supported fields. Only overrides live in `model_settings`. The owner’s permission still limits shell access. |
| Which messages are new? | Mail has one `mailbox_sync` row per account and folder. The folder identity and latest message number commit with the imported messages. Messaging services have separate history cursors and per-conversation state. |
| Can older mail trigger work? | The automation timestamps mark when reviews and receipt drafts became eligible. The archive uses a separate backward cursor and queues no reviews. Disabling a feature and enabling it again starts a new window. |
| What does calendar management mean? | `events` holds a local projection of calendar occurrences, including the recurrence identity and end time. The live calendar remains authoritative for edits. The synced event list can be replaced without touching a workout. |
| What can be edited locally? | [Drafts](../server/src/parallax/database/drafts.py) become read-only after an acknowledgement from Mail or a mailbox save. [Training logs](../server/src/parallax/database/workouts.py) keep a dated session and structured sets. Retrying the same submission is safe. |
| What is a source reference? | A locator for opening a live item, such as a search hit outside the synced mailbox. It can expire independently of a saved note. |
| What is a discovery origin? | A link from an article to the source that led to it. Several sources can lead to one article. Reading, love, dismissal and category are columns. The reader-specific document holds the published content, images, citations and updates. |

## File storage

Bok stores original bytes by digest under `files/` in the private data directory.
The database holds names, sizes, types and links to turns, saves and account items.
A workspace path names an editable copy. Repeated bytes share one stored file.
Unreferenced uploads and account copies are reclaimed after their transaction commits.
Published files keep a stable download ID.

In Settings, choose an archive policy for each connected account. On demand is the
initial choice. New starts with the change time. All adds available history.
Changing the policy stops new work outside its scope and keeps existing archived copies.
Disconnecting an account clears its local sync and archive links. Independent saves remain.

- Mail scans Inbox and Sent in bounded pages using separate checkpoints. Inline
  decorations and tracking pixels are excluded. It never follows remote image URLs.
- Telegram retrieval depends on the accessible conversation history. WhatsApp can keep
  verified cached files and payloads the connector receives. A missing payload can
  leave a gap. Disappearing and view-once content is excluded.
- The app reports pending work, gaps, scan state and storage. Automatic archiving pauses
  with less than 1 GiB plus one 50 MiB download buffer free. Account totals can overlap.
  The combined total counts identical attachments once.

## First installation over an existing store

This release needs a supervised transition. A fresh installation starts at revision
`0001`. Bok refuses to initialise in a directory containing `assistant.sqlite`.

1. Pause [automatic releases](deploy.md#checked-releases) **before merging**.
   Stage the checked release and matching iPhone build. Keep the previous release,
   receiver and unit definitions.
2. Check active requests, calls, reviews, source workers and backup jobs. When idle,
   drain writes and stop the API and workers. Preserve the entire original private
   directory, including SQLite sidecars, sessions, secrets, notebook and workspace.
   Make and verify a separate private backup.
3. Create a separate owner-only data directory. Bring over credentials, runtime
   configuration, sessions, notebook and workspace. Run the private one-time import
   from the stopped source into a new database. Keep that importer outside Git.
   Preserve stable IDs, original files, quote order, activation times and provider cursors.
4. Compare IDs and counts by type, saved targets and attachment digests, settings,
   message cursors and reading state. Require a clean foreign key check and an
   integrity check of `ok`. Test the staged data without starting connectors.
5. Switch the data directory, application, units and release receiver together.
   Check authenticated reads before resuming workers. Verify fresh sync and no
   replay of previous reviews. Install the matching phone build. Resume automatic
   releases after verification and dispose of the temporary importer.

If verification fails, stop the new services and restore the previous code, units,
receiver and whole private directory together. Preserve any new writes separately
for reconciliation. A code-only rollback cannot cross this first boundary.
For subsequent compatible releases follow [the regular deployment guide](deploy.md).
