# HTTP contract · v1

One account owns each server. Use TLS across devices and send `Authorization: Bearer <access key>` on
every request. Send JSON bodies with `Content-Type: application/json`. The server listens on loopback
by default. The separate enrollment process never serves chat requests.

| Method and path | Purpose |
| --- | --- |
| GET /v1/home | Recent chat titles, the draft queue, the discovery shelf and Studio availability |
| GET /v1/records/{id} | One record, for a specific draft or source |
| GET /v1/related/{id} | Upcoming calendar occurrences with the same participant address as a mail item or draft |
| GET /v1/receipts | Whether routine receipt acknowledgements are enabled |
| PUT /v1/receipts?enabled=true | Opt in for future complete requests, or pass false to disable |
| GET /v1/discoveries | Available findings and at most one featured ID per UTC day |
| POST /v1/discoveries | Research a public topic. The response indicates whether a new finding was stored |
| POST /v1/discoveries/{id}/saved | Keep the source and its explanation in Saved |
| POST /v1/discoveries/{id}/dismissed | Hide a finding and retain its identity for duplicate prevention |
| POST /v1/drafts/{id}/queued | Acknowledge an explicit queue result from the system mail composer |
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
`chat`, `mail`, `message`, `event`, `saved`, `draft`, `sleep`, `workout`, `discovery` and `queued`. HealthKit reads
are device-only. The server stores manually entered sets. The date is a local calendar day for
all-day entries and an ISO timestamp for timed entries. Event metadata includes the provider UID.

Home uses the first question as a stable conversation title, sorted by the latest turn.
Search with `kind=chat` to restrict results to conversations. A text query searches questions,
answers and visible panel content. Each result represents the latest match in one conversation,
with a short excerpt and the matching turn UUID in `meta.match`. The app can jump to that
exchange within the latest 100 turns.

Use `kind=attach` for a source picker. Ineligible records are excluded before pagination. A blank
attachment or global search omits future events. Type a query to include future plans. The model
boundary independently checks every selected record and its provenance.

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

A non-temporary client can provide its own `turn` UUID. Retry with the same request, including
the question, mode, attachments and draft target, to receive a completed answer without creating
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
