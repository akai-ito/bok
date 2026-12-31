# Bok prompts

Start with a **daily quote**. Compare the [selection instructions](quotes/instructions.md.j2)
with the [reader's input](quotes/input.md.j2). The [builder](quotes/__init__.py) keeps
the two apart. [The feature](../quotes.py) decides what history to load, whether to use
search and whether to accept the result.

From `server/`, preview a first pick, another pick and the local version side by side
in separate terminals. Each example uses fictional data and makes no model calls.

```sh
uv run --frozen parallax prompt quote
uv run --frozen parallax prompt another
uv run --frozen parallax prompt studio-quote
```

The first pick can ask Codex to check today's anniversaries. A replacement asks for a
different subject. A local selection leaves out web research. In all three, a reading
guide takes precedence over the profile and recent questions. Saved titles still apply.

## Where to look

| Example | Base | Task and input |
| --- | --- | --- |
| `quote` · `another` · `studio-quote` | [Short task](base/task.md) | [Passage and private reading context](quotes/) |
| `title` | Short task | [Sidebar title](chat/title.md) from two excerpts |
| `chat` | [Assistant](base/assistant.md) | [Plain replies and drafts](chat/plain.md.j2), [uploads](chat/uploads.md.j2), [web presentation](chat/web.md) and [interactive answers](interactive/chat.md.j2) |
| `voice` | [Voice](base/voice.md) | [Realtime opening](voice/start.md.j2), [call tools](voice/interactive.md) and [drawing a view](interactive/voice.md.j2) |
| `mail` | [Background](base/background.md) | [Review](background/review.md.j2) and [learning](background/learning.md) |
| `book` | [Research](base/research.md) | [Public book research](discoveries/book.md), [other categories](discoveries/) and [media](discoveries/media/) |

The examples show the text Bok contributes for a particular case. They omit transport
settings, tool schemas, provider-supplied context and any real account data.

- [Shared boundaries](shared/boundaries.md) apply to every Bok base. The active tool
  set and shell permissions remain code decisions. [Account instructions](shared/account.md.j2)
  depend on the tools and mode of the turn.
- [Studio search](search/studio.md) describes an optional tool. Its [separate Codex
  lookup](search/lookup.md) receives only the public query validated by [the feature](../public_search.py).
- Discoveries uses [private local selection](discoveries/selection.md.j2) before
  [public research](discoveries/__init__.py). Keep the reader's notes out of the research input.
- [Routing and editorial decisions](routing/) use Studio's named choices. Keep the choice keys
  and validation in Python.

## What goes where

Both hosted and Studio text models use the same ephemeral Codex thread.
The CLI previews show the same sections for either choice.

| Bok argument | Codex app-server field |
| --- | --- |
| `base_instructions` | `thread/start.baseInstructions` replaces the default base for this thread |
| `instructions` | `thread/start.developerInstructions` also includes enabled tool instructions |
| `input` | Text item in `turn/start.input` |
| `response_type` | Pydantic schema in `turn/start.outputSchema` |
| `tools` | The assistant catalogue becomes `thread/start.dynamicTools` |

Codex can add runtime context. Native web search is available only with the hosted
provider. An eligible Studio chat gets the filtered public lookup tool instead.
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
