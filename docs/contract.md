# HTTP contract · v1

One account owns each server. Use TLS across devices and send `Authorization: Bearer <access key>` on
every request. Send JSON bodies with `Content-Type: application/json`. The server listens on loopback
by default. The separate enrollment process never serves chat requests.

| Method and path | Purpose |
| --- | --- |
| GET /v1/status | Service version, Studio availability and the last state of each source |
| GET /v1/usage?days=7 | Per-engine UTC aggregates, between 1 and 365 days |
| GET /metrics | Prometheus counters and histograms for the current process |
| GET /v1/search?q=paper&kind=mail | Literal substring search. Omit kind for all sources. Use limit and offset |
| GET /v1/calendar?start=2030-05-01&end=2030-06-01 | Start inclusive, end exclusive. Up to 370 days, including events spanning the start |
| GET /v1/threads/{id} | Last 100 turns in chronological order, with status and answer data |
| POST /v1/chat | One streamed turn |
| POST /v1/notes/saved | Store a title and body, with an optional origin record ID |
| POST /v1/notes/draft | Store an unsent draft. A mail origin supplies the recipient |
| PUT /v1/drafts/{id} | Edit a local draft |
| DELETE /v1/notes/{id} | Remove a local draft, saved item or training log |
| POST /v1/workouts | Store day, name, duration in seconds and sets |

A searchable item has `id`, `kind`, `source`, `title`, `body`, `date` and `meta`. Kinds are
`chat`, `mail`, `message`, `event`, `saved`, `draft`, `sleep` and `workout`. HealthKit reads
are device-only. The server stores manually entered sets. The date is a local calendar day for
all-day entries and an ISO timestamp for timed entries. Event metadata includes the provider UID.

## Streaming

```json
{
  "question": "Compare 3, 5 and 8 kilometres across three runs in a chart.",
  "mode": "codex",
  "temporary": true
}
```

`mode` accepts `codex`, `studio`, `auto` or `web`. The last two enable routing and explicit web
search respectively. Auto can select web search. A model sees the request, up to six preceding
completed turns, and up to six explicitly attached source records. The server refuses messaging
records and derivatives. To generate an editable draft, send `draft_for` with the source mail ID.
The server checks that the reply and attachment refer to the same email.

Responses are newline-delimited JSON. Read one event per complete line. Do not buffer the entire
stream in a reverse proxy. The first `start` supplies the thread and turn UUIDs. Subsequent events
can include `model`, `tool`, `delta`, `usage`, `notice` and `panel`. Only `done` marks success.
Treat a stream ending without it as interrupted. A terminal `error` contains a safe label.

A non-temporary client can provide its own `turn` UUID. Replaying that ID and the original question
returns a completed answer without creating a second draft. A concurrent or interrupted turn returns
409. Send `thread` to continue. An interrupted entry stays in history and is excluded from subsequent
context. A temporary turn stays out of the conversation database. Pass `previous` as question and
answer pairs to continue it. Aggregated performance counters still increment.

The client accepts validated data only. A chart has a title, unit and up to 30 label/value pairs.
A checklist uses labels. The phone owns selection, table mode and ticking. A bundled illustration
uses a separate local document with a restricted vocabulary of shapes and arithmetic. Remote answers
cannot execute code, open links automatically or call native APIs.
