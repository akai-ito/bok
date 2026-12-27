# Running Parallax

Use a dedicated account on a private host. The service has one owner. Its bearer key grants
access to that owner's records. Keep it behind authenticated private networking and HTTPS.
Never forward the service through a public tunnel.

## Server

Install uv, Python 3.12 or 3.13 and libmagic. On macOS use `brew install libmagic uv`.
On Debian or Ubuntu install the distribution's libmagic runtime. Install the Codex CLI and
sign in interactively with `codex login` if you intend to use Codex or web search.

```sh
git clone https://github.com/akai-ito/parallax.git ~/parallax
cd ~/parallax/server
uv sync --frozen --python 3.12
uv run parallax init
uv run parallax serve
```

Initialization creates a random access key in `~/.local/share/parallax/access.token`, once.
To use a different data directory, set `PARALLAX_HOME` on every command. Protect this directory
with mode 0700. It contains personal conversations, login sessions and credentials in readable
form. Protect backup copies as carefully as the originals.

For a consistent offline copy, pause **all** writers, including the API, source watchers and
one-off imports. SQLite’s online backup API can capture an open database. That snapshot covers
one database. Account sessions, credentials, settings and device-only records have separate
recovery needs. Rehearse restoration in isolation with account connections disabled. Verify
integrity and open representative conversations, drafts and workouts before relying on a backup.

For the iOS simulator on the same Mac, use `http://127.0.0.1:18745`. On a Linux host joined to
a tailnet, one possible private endpoint is `tailscale serve --bg --https=9444 http://127.0.0.1:18745`.
Check `tailscale serve status` and confirm that the chosen port is tailnet-only. Use the resulting
HTTPS address in **Tools → Settings**. Transfer the access key through a trusted local channel.
The phone keeps it in Keychain. Never put a key in a URL, screenshot or issue.

### Model configuration

| Variable | Purpose |
| --- | --- |
| `PARALLAX_CODEX` | Absolute path to the signed-in Codex executable. Defaults to `codex` on PATH |
| `PARALLAX_MODEL` | Initial Codex model ID for each task. Defaults to `gpt-6.1-terra` |
| `PARALLAX_STUDIO` | Private Ollama base address with access to `/api/chat` and `/v1/systemone` |
| `PARALLAX_LOCAL` | Installed chat model, default `qwen4:35b-a3b-nvfp4` |
| `PARALLAX_DECIDER` | Installed decision model, default `pplx-decider-flash:4b` |

For remote Ollama, use an authenticated private connection, for example an SSH tunnel bound to
loopback on the service host. Set `PARALLAX_STUDIO=http://127.0.0.1:18747` when forwarding that
port to the model host's local port 11434. Automatic mode asks the decision model to select the
route. Codex web search requires access from the service host. The app does not require an
OpenAI API key.

**Settings → Model defaults** sets the Codex model for chat, mail drafts and discovery independently.
The composer offers model and reasoning effort for a single answer. Chat can search the web as
needed. Usage since this change separates turns that start a search from other Codex calls.
Earlier Codex totals include both. Discovery has its own research counter.

Use **Tools → Server activity** for daily aggregates. A Prometheus scraper can read `/metrics`
with the same bearer key. The optional environment variables `PARALLAX_CODEX_USD_PER_MILLION`,
`PARALLAX_STUDIO_USD_PER_MILLION` and `PARALLAX_DECIDER_USD_PER_MILLION` accept three comma-separated
prices per million input, cached input and output tokens. Omit unknown rates. These estimates
do not represent a subscription invoice.

## iPhone

Install Xcode 26 or later and XcodeGen. Generate the project with `cd ios && xcodegen generate`.
For a physical device, create two private files under `ios/Config`. Set `DEVELOPMENT_TEAM` and
`PRODUCT_BUNDLE_IDENTIFIER` in both `Local.xcconfig` and `WidgetLocal.xcconfig`. The widget's
identifier must extend the app's identifier. Enable HealthKit and Time Sensitive Notifications
for the app on your team. Keep the generated project, local overrides and signing material private.
An install with an existing bundle identifier replaces that app.

Run the Parallax scheme on the device. Approve access to relevant contacts, calendars, notifications
or health data when using those features. Widgets can be added from the iOS widget picker. Starting
a workout creates the training Live Activity when permitted. Manually logged sets go to your
Bok server. HealthKit readings stay on the phone. Use **Health → Use Apple Health** to grant
read access. Missing nights within a period with sleep records count as zero after local noon.
A period without any sleep readings stays blank. Select a missing night to enter sleep in
Apple Health. Bok requests write access when you save. Ending a new session offers to save
a functional strength workout in Apple Health. Turn this off if the Watch is recording it too.

## Opt-in connections

The server never starts an account import during initialization. Each source uses its own process.
Use `parallax sync SOURCE` for a single refresh or `parallax watch SOURCE` for an ongoing connection.
Run only one process per source. Stop the corresponding watcher before pairing again.

**iCloud.** Create `icloud.json` in the private data directory, mode 0600, with `apple_id`,
`app_password` and an IANA `timezone`. Use an app-specific password. The reader uses IMAP EXAMINE,
BODY.PEEK and CalDAV discovery and REPORT. It imports the last 60 inbox messages and expands calendar
events from 90 days ago to a year ahead. The watcher refreshes every 15 minutes. The cache may retain
messages that leave the inbox. The reader doesn't write to Mail or Calendar.

**Telegram and WhatsApp.** Read the providers' terms before connecting. WhatsApp uses an unofficial
linked-device client with account risk. Telegram requires your own registered application. These
sessions are powerful account credentials even though the reader has no outbound message operation.
The assistant excludes their imported messages from model requests.

1. On the server, run `uv run parallax pair` in an interactive terminal.
2. For a remote server, forward port 18746 over SSH with `ssh -N -L 127.0.0.1:18746:127.0.0.1:18746 HOST`.
3. Visit `http://127.0.0.1:18746` locally. Enter the single-use terminal code. Enter the Telegram
   app credentials and scan each service's QR code on your phone.
4. Close the page, stop pairing and close the tunnel. Start the source commands separately.

Telegram imports up to 25 recent text messages per available dialog, followed by new events in
watch mode. WhatsApp receives the history delivered to the linked device and new messages while
connected. One-time sync listens for 30 seconds by default. Neither provides a complete archive.
Revoke linked sessions in the original apps to disconnect them.

## Optional research and drafts

With Codex signed in, use **Tools → Discoveries → Explore a topic** or run
`uv run parallax research --topic "A tabletop optical experiment"`. Research sends the topic and
prior discovery titles and URLs to web-enabled Codex. Keep the topic public. No account messages
are selected. Review the linked source yourself. Search completion and response validation do
not establish the truth of a claim. Home features at most one new result per UTC day. Skipping a
day is normal.

Receipt drafts start disabled. In Settings, turn on **Prepare receipt acknowledgements** to
consider new mail asking only for confirmation of receipt. Drafts wait for review. The mail
composer requires an account configured on the iPhone.

## Linux user services

For a checkout in `~/parallax` with the default data directory, put model environment variables
in `~/.local/share/parallax/service.env`, mode 0600. Stop any foreground test server before
starting the user service.

```sh
mkdir -p ~/.config/systemd/user
cp ~/parallax/deploy/*.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now parallax.service
systemctl --user status parallax.service
```

For each configured account, explicitly enable the corresponding service, for example
`systemctl --user enable --now parallax-source@icloud.service`. Other instance names are
`telegram` and `whatsapp`. An account failure stops its watcher. Check its status before
restarting. User services depend on the host's login and lingering policy.

Only the main service reads `service.env`. Both units read the optional
`~/.local/share/parallax/storage.env`. For a custom store put a single
`PARALLAX_HOME=/absolute/path/to/data` line in that file, set its mode to 0600 and export the
same value for manual imports. Keep model secrets in `service.env`.

## Verification

```sh
cd server
uv run --frozen ruff check src tests
uv run --frozen ruff format --check src tests
uv run --frozen pytest -q
cd ../ios
swift test --package-path Logic
xcodegen generate
xcodebuild -project Parallax.xcodeproj -scheme Parallax \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

On a dedicated iPhone simulator use **Product → Test** on the **DesignLab** scheme to inspect
the shared components and on the **Parallax** scheme to run the standard UI suite. The live model and
example database journeys are excluded by default. The example store can be created with
`uv run python tests/example.py /path/to/a/new/directory` from `server`. Use that directory as
`PARALLAX_HOME` on an isolated test service. Never use a personal account for public screenshots.

To test the interactive flows, enable individual tests under the Parallax scheme in Xcode.
`testModelPicker` exercises menus without sending a question. Its example account needs Terra
and GPT-6 Luna. Run `testPendingMailArchive` last on a fresh example store. It simulates a pending acknowledgement
and removes the example draft from review without opening Mail.
`testExampleServerScreens` expects the example inbox. `testLeaveDuringReply` creates a fictional
chat on that example server and uses a model. `testLiveReply`, `testReadingAndStop` and
`testGroceryInteraction` require an authenticated service with a working model and use temporary
questions. `testOrdinaryConversation` sends a fictional request, then finds it in history. It
leaves a conversation titled with a Test prefix on the selected server. `testFindChat` searches
for that example by title. The UI tests take over the display. Use a dedicated device or simulator
with no active training session. Test attachments and screen recordings stay outside version control.
