# Parallax

A personal assistant for one iPhone and one private server. Start a conversation, review a reply,
or open a plan in its original context. The SwiftUI client handles the interaction. A Python
service keeps the history, connects to accounts, and routes model requests.

<p align="center">
  <img src="docs/images/home.png" width="23%" alt="A quotation and a suggested experiment on an OLED black screen">
  <img src="docs/images/chart.png" width="23%" alt="An interactive elevation chart for a fictional walk">
  <img src="docs/images/shopping.png" width="23%" alt="A single interactive shopping list for a lemon tart">
  <img src="docs/images/plans.png" width="23%" alt="Month view with a tentative printmaking class">
</p>

## Try it

A Mac with Xcode 26 and XcodeGen builds the app. For the service, install Python 3.12 or 3.13,
uv and libmagic. The [deployment guide](docs/deploy.md) covers Linux, iPhone signing, models,
account pairing and private access.

```sh
cd server
uv sync --frozen
uv run parallax init
uv run parallax serve
```

In another terminal, from the checkout root, run the following.

```sh
cd ios
xcodegen generate
open Parallax.xcodeproj
```

Run the **Parallax** scheme in an iOS 26 simulator. Open **Menu → Settings**, enter
`http://127.0.0.1:18745` and the key from `~/.local/share/parallax/access.token` on the same Mac.
For real conversations, sign in to Codex on the server or configure an Ollama host. Use the
[first-run guide](docs/setup.md) to connect accounts and activate their watchers on the phone.

## What you can do

- **Chat.** Keep separate threads or use a temporary conversation. See public tool progress while an
  answer streams. Scrub a chart, switch it to a table, or tick off groceries as the items arrive.
  Open or share a file returned by the assistant. Switch chats without cancelling an
  ordinary reply or losing an unsent follow-up.
- **Find.** Search across conversations, saved answers, mail, events and recent messages. Attach
  an email or event to a question. Choose **Chats** to search inside replies and interactive
  answers. Connected chats can look up messages, live mail and calendar items.
- **Library.** Open a recent bookmark or choose **All saved**. Switch to **Discoveries** to
  explore a topic. Practise a word, open Mail or Messages, or tap the draft count to review replies.
- **Discover.** Explore a public topic and see the original source. Save a finding for later or dismiss it. The train illustration lives in Discoveries.
- **Mail.** Browse Inbox and Sent or search account folders. Review Reply All with the
  original thread and selected files. Save it to account Drafts and send it yourself.
- **Automation.** Choose accounts, access and history on the [setup screens](docs/setup.md). The [optional worker and manual audit](docs/mail-and-attention.md)
  can process mail and messaging context on the Mac Studio and hosted Codex.
- **Plans.** Open the calendar in any chat to see upcoming events, tentative commitments and
  overlaps. Scroll for later days or choose Earlier plans to look back.
- **Health.** Compare sleep, training and daily steps over four weeks. Select a day for details,
  or switch to seven days for sleep stages and workout times. Start a bodyweight circuit,
  log sets, pause and resume. The Live Activity tracks elapsed time and the last set.
- **Shortcuts.** Jump to drafts or training from system shortcuts. Add the daily line or a
  launcher widget to the Home Screen.

<p align="center">
  <img src="docs/images/draft.png" width="28%" alt="An editable draft beside the contact and original email">
  <img src="docs/images/server.png" width="28%" alt="Illustrative server activity by engine, with latency and token counts">
</p>

Screenshots use illustrative prompts, fictional records and example server counters. The chart
came from a live request. The illustrated train discovery ships with the app.

## Current boundaries

This is an early test build. Live Activities, lock-screen alerts, HealthKit and the Mail, Calendar
and Contacts handoffs still need validation on signed hardware. An original email link depends on
Mail recognizing its Message-ID. The native composer creates a new message. Connected
IMAP replies have a separate preview and verified save to the provider’s Drafts folder.

Imports cover a window of recent text. Source deletions and edits are only partially reflected.
There is no automatic delivery, unattended discovery engine, voice conversation, or Watch workout
writer. Account linking is optional. Review provider terms and the unofficial WhatsApp client risk
before pairing. The server is a single-user application and has no public signup flow.

## Choose how to answer

Codex starts with GPT-6.1 Terra and can search the web when a question calls for it.
Tap the model under a draft question to choose a different model or reasoning effort for one
answer. **Settings → Model defaults** keeps separate choices for chat, mail drafts and discovery.
The picker reads the signed-in account’s available text models. A dedicated mail draft uses
the email without web search and always waits for review. With a configured local model host,
**Mac Studio** answers locally and **Automatic** picks between local and hosted models.

## Explore the design system

Open **Menu → Design Lab** in a Debug build or run the **DesignLab** simulator scheme.
Try the same checklist and search filters as the app, inspect colour pairings, or drag through
the effort preview on the Motion tab. Samples work offline and leave your model and workout
settings alone. An iPhone is needed to feel the feedback.
The [engineering guide](docs/engineering.md) explains how to review a feature and its failure cases.

## Contribute

The [HTTP contract](docs/contract.md) describes streaming, retries and storage.
The [deployment guide](docs/deploy.md) includes test commands and explains where personal data
lives. Keep examples synthetic and runtime files outside this repository.
