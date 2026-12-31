# HTTP API

Every request needs `Authorization: Bearer <access key>`. Only GET /metrics also accepts a dedicated scrape key. Use private HTTPS between devices.
Send `Content-Type: application/json` on every POST, including empty ones.
See [setup](setup.md#setup-api) for activation and [access](tools.md) for grants and side effects.

## Core routes

| Method and path | Purpose |
| --- | --- |
| GET /v1/home | Recent chat titles, the draft queue, the discovery shelf and Studio availability |
| GET /v1/records/{id} | One record, for a specific draft or source |
| GET /v1/related/{id} | Upcoming calendar occurrences with the same participant address as a mail item or draft |
| GET /v1/studio | Configured Ollama model and its advertised reasoning levels and default |
| GET /v1/threads | Active titles by last update, with offset, limit and optional archived=true |
| PATCH /v1/threads/{id} | Set title (1–120 characters), archived, or both |
| DELETE /v1/threads/{id} | Delete this conversation. Independent saves and drafts remain |
| GET /v1/models | Available Codex text models, supported reasoning efforts, standard efforts and saved task defaults |
| PUT /v1/models/{purpose} | Save a valid model ID for chat, mail or discovery |
| GET /v1/receipts | Whether routine receipt acknowledgements are enabled |
| PUT /v1/receipts?enabled=true | Opt in for future complete requests, or pass false to disable |
| POST /v1/drafts/{id}/queued | Acknowledge an explicit queue result from the system mail composer |
| GET /v1/status | Service version, Studio availability and the last state of each source |
| GET /v1/usage?days=7 | Per-engine UTC aggregates, between 1 and 365 days |
| GET /metrics | API histograms, aggregate worker and model counters, sync freshness and worker health |
| GET /v1/search?q=paper&kind=mail | Literal substring search. Omit kind for all sources. Use limit and offset |
| GET /v1/calendar?start=2030-05-01&end=2030-06-01 | Start inclusive, end exclusive. Up to 370 days, including events spanning the start |
| GET /v1/threads/{id} | Last 100 turns in chronological order, with status and answer data |
| POST /v1/push | Register this iPhone with a hexadecimal device token, sandbox flag and device preview key |
| DELETE /v1/push | Remove the device registration |
| GET /v1/updates | Resolve the Assistant Updates thread and latest update ID |
| GET /v1/files/{id} | Download the original snapshot of a regular chat upload or a file published by the assistant |
| POST /v1/chat | Start one server-owned turn and stream events |
| GET /v1/turns/{turn}/stream?after=0 | Rejoin an active turn or read a completed snapshot |
| DELETE /v1/turns/{turn}/generation | Stop active generation and keep the saved question |
| POST /v1/notes/saved | Store a title and body, with an optional origin record ID |
| POST /v1/notes/draft | Store an unsent draft. A mail origin supplies the recipient |
| PUT /v1/drafts/{id} | Edit a local draft |
| DELETE /v1/notes/{id} | Remove a local draft, saved item or training log |
| GET /v1/workouts?start=&end= | Local workout logs with sets, ordered by day and ID. Inclusive start and exclusive end (ISO dates, 1–366 days). No calendar sync or response caching. |
| POST /v1/workouts | Store day, name, duration in seconds and sets |

Records have `id`, `kind`, `source`, `title`, `body`, `date` and `meta`. All-day dates are local
calendar days. Timed events use ISO timestamps. A source's `last` stays null until first success
and survives a failed sync. HealthKit readings stay on the device. Workouts take 1–1,000 sets.
Reuse the workout UUID to retry identical content. Different content returns 409.

## Search and messages

Home shows 25 active chats. Archive removes a chat from Home and search. A reply reopens it.
Changing or deleting an active turn's thread returns 409. Search with `kind=chat` returns
one result per thread with its latest matching turn in `meta.match`. Use `kind=attach` for
eligible sources. Blank searches omit future events. Mail uses live IMAP, messaging uses
synced records and notebook hits link to the current page via `meta.linked`.

With `progressive=true`, each newline-delimited JSON object replaces the requested page.
Keep the query and offset fixed. Check `errors` and wait for `pending` to be empty before
treating `items` as final.

| GET under `/v1` | Result |
| --- | --- |
| `/conversations` | Synced chats. Filter by `source=WhatsApp` or `source=Telegram`. Only unique direct pairs with the same international number merge |
| `/conversations/unread` | Chats with confirmed unread state. A row's `unread` is a message count, zero for an explicit flag, absent if unknown |
| `/conversations/search` | Messages matching `q`, optional `source`, `offset`, `limit`. Quoted text is excluded |
| `/conversations/{key}` | Messages before an optional `before` message ID. Opening here sends no read receipt |
| `/conversations/{key}/senders` | Observed people and unverified names. Membership may have changed |
| `/messages/{key}/context` | Selected message, up to 19 earlier messages and any retained quoted parent. `speaker` identifies the author of `body` |
| `/messages/{key}/image`, `/conversations/{key}/photo` | JPEG previews when available |

## Mail

| Method and path | Request and result |
|---|---|
| GET /v1/mail/accounts | Configured provider IDs and display names |
| GET /v1/mail/activity | Automatic review setting and latest 30 background mail reviews |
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
A null search folder selects provider Drafts. Review recipients, signature, quoted text and
files before confirmation. If verification fails, check Drafts before retrying. Acknowledging
a queued draft is idempotent. Only the system mail composer sends it.

## Notebook and reading

- GET `/v1/memory` lists import candidates. PUT `ids` to import. GET `/v1/memory/pages`
  lists current pages. GET or PUT `/v1/memory/pages/{id}` with title, body and revision.
  A stale revision returns 409. GET or PUT `/v1/personal` for profile and writing style.
- GET `/v1/quote` selects once per local day. POST requests another. Both return `day`, `text`,
  `author`, `source` and a private `reason`. The configured model sees saved titles, earlier
  selections and up to 2,600 characters of `topics/daily-reading.md`. Without a guide it sees
  the profile and up to four recent opening questions. Attribution can be wrong. The server
  retains 30 choices. Only the text, author and expiry reach the widget.

## Practice

POST `/v1/practice` with a `thought` of 3–400 characters or `sources` from questions,
messages, mail and reading. Optional `avoid` excludes up to 50 phrases. Studio receives up to
five excerpts per selected source and returns a source and a card or null.
POST `/v1/practice/check` with phrase, meaning, challenge and sentence for `fits` and `note`.

GET `/v1/practice/suggestions` for `enabled`, `day`, `status` and `suggestions`. POST a boolean
`enabled` to the same path. With background work enabled, Studio prepares up to ten exercises
daily from saved chat questions and reading only. Suggestions last three local days.
Review history stays on the phone.

## Discoveries

GET `/v1/discoveries` returns `items` newest first. Filter with `origin=id` or up to 60
comma-separated `origins`. Browsing changes nothing. POST a public `topic` to the same path
to research it. The response says whether a new finding was stored in `found`.

The unfiltered shelf also returns `opening`, a short list of rows of unread IDs.
A two-item row has a sourced connection. The phone shows these once above the
remaining chronological items and keeps the order while the reader browses.
Origin-specific responses omit this cross-article context.

POST `/v1/discoveries/{id}/{action}` with `read`, `unread`, `later` or `hidden` to set
`meta.reading`. Use `saved` to keep a copy with updates, `dismissed` to remove a finding
from the shelf while retaining its identity for deduplication.
Use `love` or `unlove` to set `meta.loved` independently of saving, reading or ranking.

POST `/v1/discoveries/{id}/research?scope=artwork` to check missing lead art or use
`scope=article` for a fresh article. The response includes `found`. Artwork repair
keeps the article text, updates and source context intact. When background work is
enabled, the worker looks for missing leads and retries after six hours and again
after two days. It skips hidden, dismissed and restricted entries.

For automatic research, Studio selects a public subject from incoming messages or mail
using the Discovery preferences page. Hosted research receives the subject, category and
date. Findings need an observed HTTPS source. See `meta.discovery` for origins, references,
images and follow-ups. A sourced development in `meta.updates` can reopen a read item.
Later and hidden items keep their status.

## Chat

POST `/v1/chat` with a `question` and `mode` of `codex`, `studio` or `auto`. Continue with
`thread`. Check available `model` and `effort` overrides against the selected provider.
Routing failures stop the turn. Context includes up to six completed turns and up to six
explicit `attach` record IDs. Use `draft_for` with the matching mail ID for an editable
reply. Drafts skip web search and interactive answers.

Explicit Studio chats can send up to two public queries to Codex. Typed names can enter a
query. Temporary, automatic, draft and background turns cannot use this Studio lookup.
Temporary chats use `temporary: true` and client-supplied `previous` question and answer pairs.
They omit automatic personal tools, turn history and saved files. Explicit context still
reaches the selected model and aggregate usage still counts.

### Streaming and retries

- Read newline-delimited JSON without proxy buffering. Ignore blank heartbeats. `start` gives
  thread and turn UUIDs. Expect model, tool, delta, notice, usage and canvas events before
  `done` or `error`. After `steerable`, POST a unique `id` and `text` to
  `/v1/turns/{turn}/steer`. Completed actions remain in effect.
- Disconnecting leaves generation running for up to 20 minutes. Rejoin with `after=N` where
  N is the count of complete events received. A terminal `snapshot` replaces partial output.
  Unknown turns return 404. Interrupted turns and invalid live offsets return 409.
  Temporary turns can rejoin only while running. A restart interrupts pending turns.
- For regular turns supply a stable `turn` UUID. Retry the identical request to recover a
  completed answer. Changed requests, conflicting threads and concurrent retries return 409.

### Files and interactive answers

Send up to 24 `uploads` totalling 100 MiB decoded. Each has a plain `name` (≤240 UTF-8 bytes)
and padded base64 `data`. Use JPEG or PNG up to 50 megapixels, PDF or UTF-8 TXT, MD, CSV or JSON.
Invalid uploads return 422, oversized data 413. Regular replies include `uploads` and assistant
`files` with ID, name, byte count and workspace path. Deleting the thread removes its uploads.

Set `native_answers` to true for interactive replies in chat and live calls.
Each `canvas` event contains an ID, compiled script, source and completion flag.
A preview replaces the earlier drawing. The completed view includes its source.
Revisions clear the previous output. Completed turns replay the same drawing ID.
Clients without this capability receive prose. Explicit plain text requests skip drawing.

Send `edits` with the view ID and a JSON string of named values. The server resolves
the source within the current thread. Temporary chats supply `temporary_view` with
the source and values. See [Interactive answers](interactive-answers.md) for continuity and call updates.

## Voice

- POST `/v1/voice/listen` with base64 `pcm` (16 kHz, signed little-endian 16-bit mono,
  0.1–30 seconds). Silence returns empty text. Set `dictated` when submitting a transcript.
- POST `/v1/voice/refine` with `text`, `recipient` (Bok, Another AI or A person) and optional
  earlier `answers`. Studio returns up to three clarifying questions or an editable draft.
- POST `/v1/voice/speak` with `text` (1–300 characters), `voice`, `language` and Qwen `tone`
  or Voxtral `match_language`. Returns base64 WAV. See [presets](../deploy/voice_studio.py).
- POST `/v1/voice/live` with WebRTC offer `sdp`, a fresh `call` UUID, the originating
  `thread` UUID and optional `model`. Keep the NDJSON stream open for `answer` (remote SDP),
  `partial`, `exchange` and `error`. Keep the call on that thread while navigating.
  Replace exchanges by turn ID, including late tool results. The `voiceInput` field in
  the result is `speech` or `liveText`. Audio flows directly to OpenAI. Bok saves
  transcripts and tool activity without recording audio. Calls use the current
  [chat grants](tools.md) and a 20-minute session limit.
- During a call, POST `/v1/voice/live/text` with the same `call` and `thread`, a new
  `turn` UUID and `text` (1–12,000 characters). HTTP 200 returns `turn` after acknowledgement
  and persistence. Use the same ID for the streamed exchange. A conflict returns 409.
  On unconfirmed delivery (502), check the conversation before resending.
- Chat and call history include up to six recent exchanges. A finished user utterance
  survives an interrupted reply. Incomplete assistant speech is excluded from context.

## Notifications

POST `/v1/push` with a hex token, sandbox flag and base64 32-byte `preview_key`.
The generic alert uses `bok_thread` or `bok_updates: true`. The service extension opens
`bok_preview` with a device-only shared key. The base64 payload holds a 12-byte nonce,
AES-GCM ciphertext and tag, with the thread ID or `updates` as authenticated data.
Temporary chats, drafts and quiet updates send no alert.


## Usage timing

`GET /v1/usage` groups by engine over UTC days. `calls` and `all_seconds` describe all
metered calls and their mean duration. `timed_calls` counts calls with a known first output and
completion time. `first` and `seconds` are averages over that same group. With no paired timings,
`first` is null and `seconds` is the overall mean. Only historical groups with complete timing
coverage enter the comparison. Token and error totals include all recorded calls. The dashboard
filters paired timings to successful calls.
