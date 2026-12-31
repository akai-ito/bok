# Development and tests

[Generate the Xcode project](../README.md#try-it-offline) before building either app.
Run these checks from the repository root.

```sh
(cd server/visual-lab && npm ci --ignore-scripts)
(cd server && uv sync --frozen --python 3.12 &&
  uv run --frozen ruff check src tests &&
  uv run --frozen ruff format --check src tests &&
  uv run --frozen pytest -q)
python3 -m unittest discover -s deploy/release
python3 -m unittest discover -s deploy/monitoring
swift test --package-path ios/Logic
```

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
