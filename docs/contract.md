# HTTP contract · v1

One account owns each server. Use TLS across devices and send `Authorization: Bearer <access key>` on
every request. Send JSON bodies with `Content-Type: application/json`. The server listens on loopback
by default. The separate enrollment process never serves chat requests.

The [mail API](mail-and-attention.md#mail-api) covers direct provider search, threads,
attachment previews, mailbox actions and saving a verified reply to Drafts.

| Method and path | Purpose |
| --- | --- |
| GET /v1/home | Recent chat titles, the draft queue, the discovery shelf and Studio availability |
| GET /v1/records/{id} | One record, for a specific draft or source |
| GET /v1/related/{id} | Upcoming calendar occurrences with the same participant address as a mail item or draft |
| GET /v1/models | Available Codex text models, supported reasoning efforts, standard efforts and saved task defaults |
| PUT /v1/models/{purpose} | Save a valid model ID for chat, mail or discovery |
| GET /v1/receipts | Whether routine receipt acknowledgements are enabled |
| PUT /v1/receipts?enabled=true | Opt in for future complete requests, or pass false to disable |
| GET /v1/discoveries | Findings in reverse chronological order and at most one featured ID per UTC day |
| GET /v1/discoveries?origins=id1,id2 | Findings for up to 60 incoming item IDs, with no featured item. A single ID can also use `?origin=id` |
| POST /v1/discoveries | Research a public topic. The response indicates whether a new finding was stored |
| POST /v1/discoveries/{id}/{action} | Set reading status using unread, read, later or hidden. Independent of saving |
| POST /v1/discoveries/{id}/saved | Keep the source and its explanation in Saved |
| POST /v1/discoveries/{id}/dismissed | Hide a finding and retain its identity for duplicate prevention |
| POST /v1/drafts/{id}/queued | Acknowledge an explicit queue result from the system mail composer |
| GET /v1/status | Service version, Studio availability and the last state of each source |
| GET /v1/usage?days=7 | Per-engine UTC aggregates, between 1 and 365 days |
| GET /metrics | Prometheus counters and histograms for the current process |
| GET /v1/search?q=paper&kind=mail | Literal substring search. Omit kind for all sources. Use limit and offset |
| GET /v1/calendar?start=2030-05-01&end=2030-06-01 | Start inclusive, end exclusive. Up to 370 days, including events spanning the start |
| GET /v1/threads/{id} | Last 100 turns in chronological order, with status and answer data |
| GET /v1/files/{id} | Download the original snapshot of a regular chat upload or a file published by the assistant |
| POST /v1/chat | One streamed turn |
| POST /v1/notes/saved | Store a title and body, with an optional origin record ID |
| POST /v1/notes/draft | Store an unsent draft. A mail origin supplies the recipient |
| PUT /v1/drafts/{id} | Edit a local draft |
| DELETE /v1/notes/{id} | Remove a local draft, saved item or training log |
| POST /v1/workouts | Store day, name, duration in seconds and sets |

A searchable item has `id`, `kind`, `source`, `title`, `body`, `date` and `meta`. Kinds are
`chat`, `mail`, `message`, `event`, `contact`, `memory`, `saved`, `draft`, `sleep`, `workout`, `discovery`, `mailbox` and `queued`. HealthKit reads
are device-only. The server stores manually entered sets. The date is a local calendar day for
all-day entries and an ISO timestamp for timed entries. Event metadata includes the provider UID.

The status of each source includes `last`, the time of its last completed sync. It is null
until the first success. A stopped source keeps its previous successful time and count.

When Mail confirms a message is queued, the client remembers the pending archive locally.
Acknowledging it again is safe. This endpoint never sends mail. An edit arriving after a
draft is archived or deleted returns 404.

A workout takes one to 1,000 sets. Supply a stable UUID in `id` to retry a save.
Identical requests with that ID return the original record. Conflicting content returns 409.
Omitting the ID creates a new record per request.

Home uses the first question as a stable conversation title, sorted by the latest turn.
Search with `kind=chat` to restrict results to conversations. A text query searches questions,
answers and visible panel content. Each result represents the latest match in one conversation,
with a short excerpt and the matching turn UUID in `meta.match`. The app can jump to that
exchange within the latest 100 turns.

Use `kind=attach` for a source picker. Ineligible records are excluded before pagination. A blank
attachment or global search omits future events. Type a query to include future plans. The model
boundary independently checks every selected record and its provenance.

`GET /v1/conversations/unread` counts chats with confirmed unread state once across linked sources.
Directory rows include `selfChat` and optional `unread`. A positive value counts messages, zero
means explicitly marked unread, and absence supplies no positive evidence. WhatsApp snapshots
can be incomplete. Reading a conversation here sends no read acknowledgement.
An archived private Telegram chat with a deleted account is excluded from the directory
and unread count. Unarchiving restores it. Its messages remain searchable until the provider
reports a message deletion. Channel deletions are scoped to that channel.
`GET /v1/conversations/{key}/senders` returns observed `people` with an ID and optional name or
phone, and a separate list of unverified `names`. It makes no claim about current membership.

Recent mail scans regular folders including archive, omitting drafts, junk and trash. In
`POST /v1/mail/search`, a null folder explicitly selects the provider's Drafts folder.
This is distinct from the local review queue. Formatting uses plain text and a passive HTML
alternative. Attachments remain separate files. A read-only original link can follow a filed
message within its account by verified Message-ID. Write actions keep their strict original UID.

WhatsApp and Telegram searches exclude quoted reply text from matching. In model tools
and attachments, `speaker` identifies the sender of `body` and `title` names the conversation.
The separate `in_reply_to` contains the original speaker and text. The `reply` ID is
available only for an original in the same source and chat. With only a quoted excerpt,
the original speaker is `unknown`.

## Mot juste

`POST /v1/practice` accepts either a short `thought` (3–400 characters after trimming) or
a list of `sources` from questions, messages, mail and reading. Optional `avoid` excludes
up to 50 known expressions. On demand, the server samples at most five excerpts from
the local records of each selected source and asks Studio for one exercise. No web tools
or downloads are involved. `source` names the selected input type. `card` contains a
paraphrased thought, phrase, meaning, clue, two alternatives with their meanings, challenge
and example. A null card means no suitable exercise was selected.

`POST /v1/practice/check` sends the phrase, meaning, challenge and learner’s sentence
to Studio and returns a boolean `fits` and a short `note`. Failures return 502. The server
records only aggregate usage. The iPhone keeps the chosen cards and their next review
dates locally and clears them on account change. Temporary chats are excluded.

`GET /v1/practice/suggestions` reads the current shortlist. POST to the same path
with `{"enabled": false}` or `{"enabled": true}` to change the daily setting. Both
return `enabled`, `day`, `status` and `suggestions`. A suggestion has a day, source
and card. A disabled or unconfigured worker returns no cards. A batch can be waiting,
preparing, ready, empty or in error. Existing suggestions remain visible for three
local calendar days, including the day of generation.

When Studio and background work are enabled, the attention worker prepares up to ten
exercises a day from completed saved chat questions and reading excerpts. Temporary
chats, drafts, mail and messages are excluded from automatic selection. The server
stores generated exercises and a recent phrase list. The phone stores selections,
skips and first-attempt scores. Hints count as assisted attempts. Only unassisted
recall on three distinct days moves a card out of Learning. All words keeps it.

## Studio speech

Set `dictated` on the normal chat request for spoken questions, including those edited
before submission. The flag changes how the answering model handles ambiguous wording.
The visible question and stored history contain the user's text alone.

`POST /v1/voice/refine` is a private editing pass. Send `text`, a `recipient` of
`Bok`, `Another AI` or `A person` and optional `answers` with question and answer strings.
The phone retains the source text and supplies prior clarifications on subsequent requests.
The Studio editor has no assistant tools. It returns up to three `questions` with choices
and an empty draft, or a `draft` with optional assumptions, glossary and practice. The
phone always offers a free response. Only explicit submission starts a conversation.
This endpoint uses the account token and local text model, independently of the speech key.

Both routes require the normal account token. The relay uses a separate service key.
Audio stays in memory. Only a submitted transcript becomes an ordinary question.

- `POST /v1/voice/listen` takes base64 `pcm` (signed little-endian 16-bit mono,
  16 kHz, 0.1–30 seconds) and returns `text`. The phone previews the current segment
  about once per second. The Studio checks for speech using Silero VAD (80 ms minimum,
  180 ms padding) before decoding with Qwen3-ASR. It returns empty text for non-speech.
  A final empty result removes only the tentative words of the current segment. Pauses
  may settle segments. Only the user can submit a turn.
- `POST /v1/voice/speak` takes `text` (1–300 characters), `voice`, `language` and one
  model-specific control. It returns base64 `wav`. The preset identifies the synthesiser.
  - Qwen uses `sohee`, `serena`, `vivian` or `ryan`, a `tone` of `warm`, `natural` or
    `bright` and a language of English, French or Spanish.
  - Voxtral uses `casual_female`, `cheerful_female`, `neutral_female`, `casual_male`
    or `neutral_male` and a boolean `match_language`. It also supports German, Italian,
    Portuguese, Dutch, Hindi and Arabic. When enabled, language matching uses the
    corresponding female or male preset for non-English speech. The Arabic preset
    is male only. Turning it off keeps the exact selected preset for all languages.
  - The client can schedule two upcoming passages during playback. A voice change
    drops the old audio cache. Speech settings are independent of the answering model.
- Missing configuration returns 503. Model and transport failures return 502.
  Invalid payloads return 422 or 413. No audio is forwarded to a second provider.

Run `deploy/voice_studio.py` on Apple Silicon with Python 3.13 and `mlx-audio==0.6.13`.
Preload the MLX community snapshots named in `NAMES` into the owner's Hugging Face
cache. The service runs offline. It keeps one synthesiser or the recogniser with
its small speech detector in memory. It releases idle weights after about 150
seconds. Use one private random ASCII `voice.token` of
at least 32 characters with mode 0600 in the process working directory and in the
API data directory. Keep the listener on loopback port 18749. For separate hosts use
a private SSH forward from API loopback to Studio loopback. Keep credentials out
of the repository and out of other users' clients.

### Live Codex Voice (experimental)

Hold the waveform in a regular Codex chat to start a call directly. Tap it
for Studio voice. iOS asks for microphone access on first use. CallKit
manages audio activation, mute and hang-up. The call can continue with the
screen locked or another app open. Changing chats, leaving the chat area
in Bok or force-quitting Bok ends it. Calls stay out of Phone Recents.
The Codex server session has a 20-minute limit.

Authenticated `POST /v1/voice/live` takes a WebRTC offer `sdp`, optional chat UUID
`thread` and optional Codex `model`. The NDJSON response keeps the call open.
Events by `type` are `answer` (remote `sdp`), `partial` (transcript `role` and
incremental `text`), `exchange` (chat `thread`, stored `turn` and, when speech
is finalized, `role`) and `error` (`text`). Replace the same turn by ID.
A finalized question starts a saved turn. Replies and activity update it.
A partial reply at hang-up stays marked interrupted in storage. The chat
omits the generic interruption label. Bok stores no recording.

The server uses its ChatGPT Pro sign-in for a fresh Codex v3 session. Audio
travels directly between native WebRTC on iPhone and OpenAI. Chat context covers up to the last
three turns, completed messages only, with 1,000 trailing characters each.
Spoken requests can be delegated to the same Codex tools as typed chat.
After setup this includes source and memory tools, edits and file tools.
With **Full access → Chats** on, new calls also allow shell commands and
network access as the Bok server user, in the same workspace as typed chat.
Commands can change files without a further prompt. End the call before
changing access. The background setting is independent. Apps and MCP servers
stay disabled. Activity shows commands and searches. Plan limits apply.

## Discoveries in context

When background work is enabled, the Studio can select public subjects from a new message
or received mail. The private notebook page **Discovery preferences** guides selection.
A hosted research turn receives only the selected public subject, category and date.
A finding requires a public HTTPS primary source seen during completed search activity.

The shelf returns `featured` and `items`. For an automatic finding, `meta.topic` names the
subject, `meta.link` opens its primary source and `meta.why` explains its relevance.
Shelf entries include `meta.category` when the public subject and category match the
original selection key. Untagged entries remain available under All.
`meta.discovery` contains `origins` (incoming record IDs), `references` (title and URL),
`images` (title, URL and source page) and `followUps` (editable questions). Discoveries
can link to several messages without editing any of them. Routine repeats reuse an entry.
For a new mention that suggests change, a dated, sourced development can return a read
article to Unread. Later stays Later. Hidden stays out of the feed. The original article
remains intact. Optional `meta.updates` lists newest first with `date`, `title`, `body`,
`link` and additional `sources`. For you sorts by `meta.priority` (2 for current plans,
1 for general interest, 0 for passing mentions), breaking ties by recency. Images must
come from observed sources or the credited publisher page.
The iPhone opens on Unread. `meta.reading` defaults to unread. Opening a card alone leaves
its status untouched. Hidden findings remain retrievable and can return to Unread. Saving
preserves a copy with subsequent updates. Dismissed findings stay hidden. Automatic findings never trigger alerts or featured placement.
On iPhone, **Remind me** in a discovery schedules one local notification only after Schedule
is tapped. The device stores the record ID and chosen time. Tapping the notification reopens
the record. Rescheduling replaces it, and dismissal cancels it. No calendar entry is created.

## Notifications

After registration, a completed regular chat can send an APNs alert with `bok_thread`
set to its UUID. Assistant Updates use `bok_updates: true` instead. Tapping opens that
destination. An answer alert can include elapsed time, fixed labels for answer formats,
and counts of cited sources and files. An update alert can include a file count.
Neither payload contains chat titles, excerpts, filenames, links, or tool arguments.
Temporary chats, draft generation and quiet updates do not trigger these alerts.

## Streaming

```json
{
  "question": "Compare 3, 5 and 8 kilometres across three runs in a chart.",
  "mode": "codex",
  "temporary": true
}
```

`mode` accepts `codex`, `studio` or `auto`. Ordinary Codex turns have live web search available
even with attachments. A turn with `draft_for` uses the mail workflow and disables search.
Studio answers locally. Automatic uses the decision model to pick Codex or Studio.

The optional `model` and `effort` fields on a Codex request apply to that answer only.
Use the IDs and effort strings in `GET /v1/models`. The server checks the model and effort
against the signed-in account before asking the question. An unavailable choice stops the request.
The standard effort comes from the chosen model. The body of `PUT /v1/models/chat`, for
example, is `{"model":"gpt-6.1-terra"}`. The other purposes are `mail` and `discovery`.
Model defaults apply when Codex answers, including after an automatic routing decision.

A model sees the request, up to six preceding
completed turns, and up to six explicitly attached source records. After [setup](setup.md), regular chats can use [personal tools](tools.md), including messaging, memory and files. See [the worker and file contract](mail-and-attention.md#memory-history-and-files). To generate an editable draft, send `draft_for` with the source mail ID.
The server checks that the reply and attachment refer to the same email.

### Chat files

Send files only on submission, in the optional `uploads` array on `POST /v1/chat`.
This is separate from the `attach` list of existing source IDs. Each upload contains a
plain `name` with an extension and `data` in standard padded base64 without a data URL prefix.
For example, `{"name":"note.txt","data":"SGVsbG8="}` submits a five-byte text file.
Each turn accepts up to six nonempty files totaling at most 18 MiB of decoded data.
Use JPEG or PNG up to 50 megapixels, PDF, or UTF-8 text with a TXT, MD, CSV or JSON extension.
Names can include spaces, quotes and commas. Keep them within 240 UTF-8 bytes and omit
path separators, leading dots and control characters. Oversize data returns 413.
Malformed uploads, unreadable formats and excess file counts return 422 before a turn starts.

On completion, the `done` event, reconnect snapshot and stored turn result include
user files in `uploads` and assistant publications in `files`. Both contain
`id`, `name`, `bytes` and a workspace-relative `path`. Use the authenticated file endpoint
with the ID for previews. A retry with the same turn ID reuses the snapshot. Changing
the upload on that retry returns 409. Deleting a thread removes its upload snapshots
and their workspace files. The assistant can inspect text sections, images and PDF pages.
In temporary chat the inspector reads only the current uploads from memory. The server
creates no upload files, download IDs, tool audit entries or turn history for them.

Responses are newline-delimited JSON. Read one event per complete line. Do not buffer the entire
stream in a reverse proxy. The first `start` supplies the thread and turn UUIDs. Subsequent events
can include `model`, `tool`, `delta`, `usage`, `notice` and `panel`. Only `done` marks success.
Treat a stream ending without it as interrupted. A terminal `error` contains a safe label.

The completed routing tool event in automatic mode carries a machine-readable `engine`.
The first visible output can be text or a panel. An invalid panel or a requested draft with
no text ends in an error. The server leaves an interrupted turn out of future context.

A non-temporary client can provide its own `turn` UUID. Retry with the same request, including
the question, mode, model and effort overrides, attachments and draft target, to receive a completed answer without creating
a second draft. If present, `thread` must match the original conversation. A changed request or
a concurrent or interrupted turn returns 409. Send `thread` to continue. An interrupted entry stays in history and is excluded from subsequent
context. A temporary turn stays out of the conversation database. Pass `previous` as question and
answer pairs to continue it. Aggregated performance counters still increment.

The client accepts validated data only. A chart has a title, unit and up to 30 label/value pairs.
A checklist uses labels with optional quantity and group strings. Every panel event replaces the
previous snapshot of the same turn. Grocery rows arrive in order after the service has a complete
line. The text field carries only additional context. Render the latest panel once, including when
replaying saved history. The phone owns selection, table mode and ticking. A bundled illustration
uses a separate local document with a restricted vocabulary of shapes and arithmetic. Remote answers
cannot execute code, open links automatically or call native APIs.
