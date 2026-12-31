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

Add a new SQL revision to [migrations.py](../server/src/parallax/migrations.py). Keep previous
revisions immutable. Every worker checks the same revision ledger and applies outstanding SQL
under a single write lock. Preserve compatibility with the previous server during rollback.
Exercise a populated old database, repeated startup and a failure before committing. Never copy
a personal database into a checkout.
