<p align="center">
  <img src="ios/Bok.xcassets/BokListening.appiconset/Listening.png" width="96" alt="">
</p>

<h1 align="center">Bok</h1>

<p align="center">
  A personal assistant for iPhone, backed by a server you run.
</p>

<p align="center">
  <a href="#try-it-offline">Build the app</a> ·
  <a href="docs/deploy.md">Run the server</a> ·
  <a href="docs/setup.md">Connect accounts</a> ·
  <a href="docs/engineering.md">Development</a>
</p>

<p align="center">
  <img src="docs/images/home.webp" width="31%" alt="Home with a daily quote and the Ask anything field">
  <img src="docs/images/health.webp" width="31%" alt="A week of sleep with workouts and meditation marked at the time they happened">
  <img src="docs/images/library.webp" width="31%" alt="Library with Discoveries, mail, messages, notebook and assistant updates">
</p>

> Can you put the submission deadlines for this festival on my calendar?

Ask from a festival you saved and Bok already knows which one you mean. With calendar access,
it can add each deadline with the entry fee in the notes. Switch from typing to a call to talk
through which date to aim for. The conversation stays together.

**Home** opens with a line to read and room for a question. Attach a photo, a document or an
email. When an answer includes a checklist or a slider, you can change it and ask a follow-up
about the choices you made.

**Health** puts sleep, training and meditation on one timeline. Tap a day to see the sessions
behind a total, inspect a run or log a workout.

**Library** keeps your mail, messages, notebook and saved reading together. In Discoveries,
browse books by their covers, look through a festival’s films or open the venue details to
plan a visit.

<p align="center">
  <img src="docs/images/day.webp" width="23%" alt="Day detail showing sleep sessions, a run and heart readings">
  <img src="docs/images/books.webp" width="23%" alt="Book covers, titles and authors in Discoveries">
  <img src="docs/images/discoveries.webp" width="23%" alt="Oslo Film Festival in the Discoveries feed">
  <img src="docs/images/festival.webp" width="23%" alt="Plan a visit sheet with the festival poster and venue">
</p>

## Try it offline

On a Mac with Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen), run these
commands from the repository root.

```sh
cd ios
xcodegen generate
open Parallax.xcodeproj
```

Run the **Parallax** scheme on an iPhone simulator with iOS 26 or later. To explore the native
controls with sample data, run **DesignLab**. The populated screens above come from a connected
iPhone.

## Connect your own data

Bok is built for one person. The [SwiftUI app](ios/) handles calls, interactive answers and
Apple Health. The [Python service](server/src/parallax/) keeps conversations in SQLite and a
personal notebook in Markdown with Git history.

1. [Set up the server](docs/deploy.md) on a private network. Codex runs both hosted models
   and local models served by Ollama through the same app-server interface. The selected model
   can receive context from connected accounts.
2. Open **Set up Bok** on the iPhone and enter the server URL and access key.
3. Review [what Bok can read and change](docs/tools.md), then [connect the accounts you want](docs/setup.md).
   Chat and background work have separate permissions. Full access includes the server user’s shell.

[HTTP API](docs/contract.md) · [Interactive answers](docs/interactive-answers.md) · [Tests](docs/engineering.md) · [Releases and recovery](docs/deploy.md#checked-releases)
