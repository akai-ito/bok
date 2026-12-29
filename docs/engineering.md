# Development and tests

[Generate the Xcode project](../README.md#try-it-offline) before building either app.
Run these checks from the repository root.

```sh
(cd server && uv sync --frozen --python 3.12 &&
  uv run --frozen ruff check src tests &&
  uv run --frozen ruff format --check src tests &&
  uv run --frozen pytest -q)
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

- **Pending mail archive** consumes the sample draft. Run it last.
- Live reply, stop, history and model selection tests require their configured models. Reinstall tests belong on a disposable simulator.
