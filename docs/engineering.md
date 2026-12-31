# Development and tests

[Generate the Xcode project](../README.md#try-it-offline) before building either app.
Run these checks from the repository root.

```sh
(cd server/visual-lab && npm ci --ignore-scripts)
(cd server && uv sync --frozen --python 3.12 &&
  uv run --frozen ruff check src tests &&
  uv run --frozen ruff format --check src tests &&
  uv run --frozen pytest -q)
python3 -m unittest discover -s .github/ci
python3 -m unittest discover -s deploy/release
python3 -m unittest discover -s deploy/monitoring
swift test --package-path ios/Logic
```

## GitHub checks

The [workflow](../.github/workflows/checks.yml) starts the service tests and
[change detection](../.github/ci/iphone.py) together. The comparison uses the whole
candidate tree and the last successful push to `main`. A failed iPhone change still
needs a build even if the next commit only fixes Python.

- Changes confined to server code, tests, Python dependencies, deployment files and
  documentation can skip the Mac jobs. Changes to `server/visual-lab` count as iPhone
  changes because it generates Swift components and sample data.
- New paths, CI changes and missing comparison data trigger both Mac jobs. One tests
  Swift logic while the other builds the app and Design Lab for arm64 simulators.
- The final `iphone` job accepts both successes or an explicit decision to skip both.
  Check the summary of `changes` for the comparison commit. The Linux receiver still
  requires successful `service` and `iphone` results for the exact push.

## iPhone

In Xcode, run **Product → Test** on a dedicated simulator with no accounts or active workouts.
Use normal simulator signing for Keychain. **Parallax** exercises [app journeys](../ios/Tests/Journeys.swift).
**DesignLab** tests the [shared controls](../ios/DesignTests/Specimens.swift) offline.
The same [catalogue](../ios/DesignLab/Gallery.swift) is available in Debug builds.
Use a device for haptics, push, HealthKit and call audio.

### Opt-in tests

Keep private data out of screenshots and recordings. Never point example tests at a personal store.
From `server/`, create a disposable store with
`uv run python tests/example.py /path/to/new-directory`. Use that directory as
`PARALLAX_HOME` for a separate service. Enable individual tests in the scheme.

- **Pending mail archive** consumes the sample draft. Run it last. **App icon** starts and ends on Listening.
- Live reply, stop, history and model selection tests require their configured models. Reinstall tests belong on a disposable simulator.

## Following a model call

From `server/`, run `uv run --frozen parallax prompt quote` to inspect a fictional example.
Read the [prompt guide](../server/src/parallax/prompts/README.md), then follow
[daily quotes](../server/src/parallax/quotes.py) into [the runner](../server/src/parallax/models/runner.py).

- A plain call can use `await models.generate(task=Task.CHAT_TITLE, input=text)`.
  The defaults are Codex (`PARALLAX_MODEL`), one attempt, a 120-second timeout,
  no Bok instruction override, no web search and no account tools. The real title
  builder explicitly selects Studio. Pass the base, instructions and input separately.
  The task labels telemetry only.
- Pass a Pydantic class as `response_type` to send its schema and validate the answer.
  Raise `RejectedResponse` for a feature rule that makes an answer unusable. Only a
  rejection can trigger another attempt. Each attempt gets its own timeout. Never retry
  automatically with account tools or after streaming output.
- Use `models.stream` for live text and tool events. [Chat](../server/src/parallax/chat.py)
  supplies its own phone and web presentation rules. Hosted and Studio turns share
  [Codex thread setup, tools, steering and streaming](../server/src/parallax/models/codex.py).
  [Studio](../server/src/parallax/models/studio.py) supplies the isolated local provider,
  model discovery and reasoning settings. Routing and editorial choices still use the
  dedicated decision API. Realtime voice keeps its own connection and shares telemetry.

[Metrics](../server/src/parallax/models/metrics.py) count one request per call and one
attempt per candidate, including rejected answers. A second attempt that succeeds adds
one success to the request count and two attempts to the same task. Use Grafana to see
the reason for the rejection and the tokens reported on both attempts. See
[deployment](deploy.md#private-linux-monitoring) for the API and worker exporters.

## Chat lifecycle

[api.py](../server/src/parallax/api.py) bounds and validates requests and sends newline-delimited
JSON. [chat.py](../server/src/parallax/chat.py) owns each turn. Chat and calls share the same set
of active threads so they cannot answer on top of each other.

A subscriber can disconnect while the server keeps working. Rejoining reads the existing stream.
Stopping cancels the producer. A completed retry reads the stored answer without invoking another
model. Keep the [retry contract](contract.md#streaming-and-retries) compatible with saved turns.
Exercise these paths with `uv run --frozen pytest tests/test_resilience.py` in `server/`.

## Interactive answers

Chat and calls share the [JSX catalog](../server/visual-lab/components.json),
[stream parser](../server/src/parallax/canvas.py) and [SwiftUI renderer](../ios/Design/AnswerProgram.swift).
See [Interactive answers](interactive-answers.md) for the runtime and isolation model.

In Design Lab, open Interactive answers. Change a slider, switch to Camera bag
and select Battery. The remaining capacity should change to 940 g. Return to
Ridgeline and check that the slider kept its position. In a conversation, check
a row while the answer streams, ask for another option and check that the first
selection survives an update, a reconnect and a switch to calling.

## Schema changes

Read the [storage guide](database.md) first. Keep existing Alembic revisions immutable.
Use the disposable schema database in `server/.cache/`. Keep personal data outside Git
and outside the checkout.

```sh
cd server
mkdir -p .cache
uv run --frozen alembic upgrade head
# Edit the SQLAlchemy Core metadata, then generate and review a candidate revision.
uv run --frozen alembic revision --autogenerate -m "Describe the change"
uv run --frozen alembic upgrade head
uv run --frozen alembic check
uv run --frozen pytest -q tests/test_migrations.py
```

Review generated SQL for renames, computed columns, view dependencies and backfills.
Write view changes explicitly in the revision. Exercise a populated previous revision,
repeated startup, concurrent workers and failure before commit. Workers take a write
lock before applying pending upgrades. Preserve compatibility with the previous
server throughout an automatic release.
