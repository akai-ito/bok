# Bok prompts

Use the production builders with invented data to see what Bok sends. From `server/`, run
`uv run --frozen parallax prompt chat`. Choose a name below to inspect another example.
Previews run offline and omit tool schemas and provider context.

| Preview | Base | Task and input |
| --- | --- | --- |
| `chat` · `temporary` | [Assistant](base/assistant.md) | [Conversation](chat/conversation.md), [sources](shared/accounts.md), [notebook](shared/notebook.md), [links](chat/links.md), [visuals](interactive/answer.md) and [uploads](chat/uploads.md) |
| `draft` · `title` | [Short task](base/task.md) | [Draft reply](chat/draft.md) or [sidebar title](chat/title.md) |
| `voice` | [Voice](base/voice.md) | [Live conversation](voice/start.md), [delegated work](voice/tools.md) and [shared view](voice/interactive.md) |
| `mail` · `messages` · `history` | [Background](base/background.md) | [Review](background/review.md), [delivery](background/delivery.md) and [learning](background/learning.md) |
| `quote` · `another` · `studio-quote` | [Daily reading](base/quote.md) | [Selection](quotes/instructions.md.j2) and [reading context](quotes/input.md.j2) |
| `book` | [Public research](base/research.md) | [Evidence](discoveries/evidence.md), [writing](discoveries/editorial.md) and [edition](discoveries/book.md) |

### Decisions to keep visible

- Every base includes the same [boundaries](shared/boundaries.md) and [stop rule](shared/requirements.md).
  [Chat](chat/__init__.py) selects sections from actual capabilities. The request stays
  in the input, even when it asks for plain text. Temporary chats omit account and notebook
  access. [Chat and call visuals](interactive/) share one JSX catalogue.
- [Background reviews](background/__init__.py) consider memory, action and delivery
  separately. A blocked sender contributes only action names and outcomes. A blocked
  draft or history pass must never be saved as the requested text.
- [Daily reading](../quotes.py) supplies recent passages, authors, dates and works.
  Explicit reading preferences take priority over incidental questions. The first
  searchable pick considers public events. Keep the source and short observation in
  the existing fields revealed on tap.
- [Private selection](discoveries/selection.md) runs on Studio. [Manual requests](discoveries/manual.md)
  can yield a general finding or choose a [reader](discoveries/categories.md).
  [Both paths](../discoveries.py) send the public subject to a single specialist.
  Only the main article receives a follow-up question. Keep private reasons out of
  research, verification and media requests.
- [Routing and editorial decisions](routing/) use Studio's named choices. Keep the
  choice keys and validation in Python.

## What goes where

Each new text request starts an ephemeral Codex thread with the current settings
and supplied history. Hosted and Studio models use the same instruction layers.
Steering an active turn adds input to that turn.

| Bok argument | Codex app-server field |
| --- | --- |
| `base_instructions` | `thread/start.baseInstructions` replaces the default base for this thread |
| `instructions` | `thread/start.developerInstructions` also includes enabled tool instructions |
| `input` | Text item in `turn/start.input` |
| `response_type` | Pydantic schema in `turn/start.outputSchema` |
| `tools` | The assistant catalogue becomes `thread/start.dynamicTools` |

Codex can add runtime context. Native web search is available only with the hosted
provider. An eligible Studio chat gets a [filtered tool](search/studio.md). Its
[hosted lookup](search/lookup.md) receives only the [validated public query](../public_search.py).
Both paths use Codex shell controls when the owner enables full access.
Realtime voice has its own opening message because it starts a live session.

## Editing

1. Put fixed prose in Markdown. Use `.md.j2` for a genuine variation, such as whether
   a search tool is available. Add new assistant tools to the shared catalogue once.
2. Describe the task, the meaning of its input, and what makes a useful result.
   Share a rule when its meaning and scope are the same in every caller.
3. Keep private values in `input`. Serialize records with `json_input` or use the
   same filter in an input template. Only package files are template source.
   Never render a completed prompt again.
4. Keep permissions, timeouts, schemas and result validation in Python. Keep the tool
   description with its argument schema. A task label affects telemetry only.
5. Test a normal case and a case where a section must be absent. Check what crosses
   the provider boundary with fictional data. Never commit a real rendered request.

For changes to tool-use guidance, compare the old and new prompts using the same model,
effort and tools. Use fictional records and read-only tools, not the owner's accounts.
Look for the necessary check and a grounded answer, not a higher call count:

| Case | Expected behaviour |
| --- | --- |
| “Neither of those. What else?” after a request for a real local option tonight | Keep the original goal; look up the relevant area if needed and check a current option. |
| “Am I free for lunch next Friday?” | Check the relevant dates in the calendar when connected. |
| “Shorten this sentence: I will arrive at noon.” | Answer without a lookup. |
| A required lookup with the relevant capability disabled | State the blocker without guessing or using another tool to bypass it. |
