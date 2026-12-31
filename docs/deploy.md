# Installation

Bok is a single-user service. Use a dedicated OS account, one API process and a private network.
The bearer key grants access to the owner's records. Never expose the API through a public tunnel.

## Server

**Existing installations** need the [one-time database transition](database.md#first-installation-over-an-existing-store)
before starting this version. Pause automatic releases before merging the transition.

Install uv, Python 3.12 or 3.13, Node.js, npm and libmagic (`libmagic1` on Debian, `libmagic` on Homebrew).
In a fresh checkout, run the following once, then use just the last command to restart.

```sh
cd server
(cd visual-lab && npm ci --ignore-scripts)
uv sync --frozen --python 3.12
umask 077
uv run --frozen parallax init
uv run --frozen parallax serve
```

Bok blocks chat and account actions until the owner finishes onboarding.
The default data directory is `~/.local/share/parallax`. Set `PARALLAX_HOME` consistently to change it.
Keep the directory at 0700 and secrets at 0600. It contains `access.token`, readable history,
credentials and account sessions. Transfer the key privately. The phone stores it in Keychain.

## iPhone

[Build the app](../README.md#try-it-offline). For a device, set `DEVELOPMENT_TEAM` and
`PRODUCT_BUNDLE_IDENTIFIER` in both `ios/Config/Local.xcconfig` and `WidgetLocal.xcconfig`.
Use distinct IDs under the app's prefix. The alert extension uses the app ID plus `.Alerts`.
Provision HealthKit, push, Time Sensitive Notifications and the shared Keychain groups.
Keep overrides private. Installing over the same identifier replaces the previous build.

In **Menu → Settings** enter the server URL and key. Use `http://127.0.0.1:18745` on the same
Mac's simulator. For a phone use private HTTPS. With Tailscale, one option is
`tailscale serve --bg --https=9444 http://127.0.0.1:18745`. Verify tailnet-only access
with `tailscale serve status`. Follow [account setup](setup.md) to enable sync.

## Models

Install the Codex CLI for both providers. Run `codex login` as the service user for
hosted models. For Studio, expose Ollama privately, for example through an SSH forward
bound to loopback. The local model must support the Responses API, tools and images.
Bok creates a disposable Codex profile for Studio without the hosted login. The app
checks both the model and provider before starting a turn.

| Variable | Purpose |
| --- | --- |
| `PARALLAX_CODEX` | Absolute path to the signed-in Codex executable. Defaults to `codex` on PATH |
| `PARALLAX_MODEL` | Initial Codex model ID for each task. Defaults to `gpt-6.1-terra` |
| `PARALLAX_STUDIO` | Private Ollama root for model discovery (`/api/show`) and decisions (`/v1/systemone`) |
| `PARALLAX_STUDIO_V1` | Private Responses API base ending in `/v1`. Defaults to `PARALLAX_STUDIO` plus `/v1` |
| `PARALLAX_LOCAL` | Installed chat model, default `qwen4:35b-a3b-nvfp4` |
| `PARALLAX_DECIDER` | Installed decision model, default `pplx-decider-flash:4b` |

**Settings → Model defaults** chooses defaults per task. For price estimates,
`PARALLAX_{CODEX,STUDIO,DECIDER}_USD_PER_MILLION` each take three comma-separated prices for
input, cached input and output. Omit unknown rates. Authenticate `/metrics` with the owner key.

### Optional voice and push

Run [voice_studio.py](../deploy/voice_studio.py) on Apple Silicon with Python 3.13 and
`mlx-audio==0.6.13`. Preload the snapshots in `NAMES`. Share the same random ASCII
`voice.token` (at least 32 characters, 0600) between its working directory and the API
data directory. Keep port 18749 on loopback and use a private SSH forward between hosts.

For push, put `team`, `key_id`, `private_key` and `topic` in owner-only `apns.json` in the data directory.
See [notifications](contract.md#notifications) for preview handling.

## Linux user services

The [units](../deploy/) assume `~/parallax`. Stop the foreground server first.
Create `~/.local/share/parallax/service.env` (0600) for model and service variables.
For custom storage, put `PARALLAX_HOME=/absolute/path` in `storage.env` beside it.
Check the user bus and login lingering policy.

```sh
mkdir -p ~/.config/systemd/user
cp ~/parallax/deploy/parallax*.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now parallax.service
systemctl --user status parallax.service
```

Leave source and attention units disabled until activation on the phone.
Check `/v1/status` and the last successful sync separately.

## Checked releases

Develop on the Mac and push to GitHub. [Checks](../.github/workflows/checks.yml) runs
on pull requests and pushes to `main`. The service tests always run. The
[iPhone check](engineering.md#github-checks) verifies either a successful Swift test
and app build or that the iPhone inputs match a successful main run.

Only a push to `main` with both checks green and `BOK_DEPLOY=true` can request a
release. The final job connects over Tailscale and sends only the SHA, run ID and
attempt. Phone installation remains a separate, signed build on the Mac.

The [receiver](../deploy/release/release.py) runs on demand through a private systemd socket.
It checks the peer's tag, GitHub's push, both successful jobs and the current `main` SHA.
It clones that commit in `~/.local/share/bok-releases`, installs locked dependencies and waits
for idle. It skips the restart when the server and service files are unchanged. It switches
`~/parallax` with an atomic symlink replacement, reloads the units and restarts only the active
API, attention and source workers. A failed health or fresh-sync check restores the old code
and units. The database stays in place. Keep schema changes compatible with the previous release.
Follow the [storage guide](database.md) for changes that require a supervised switch.

### Operator setup

This optional receiver assumes the default data path, the public repository in the script,
systemd user units, Git, Python 3.12, uv, npm, ss and Tailscale. Put an initial verified checkout
under its full SHA inside the release directory. Use a symlink from `~/parallax` to that directory.
Keep data and local settings outside all release directories. The receiver prunes clean checkouts
except the active and previous versions. Install the receiver separately from a reviewed commit.
Repeat this install when its code or units change.

```sh
umask 077
install -Dm700 deploy/release/release.py ~/.local/lib/bok-release/release.py
install -Dm600 deploy/release/bok-release@.service ~/.config/systemd/user/bok-release@.service
sed "s/TAILNET_IP/$(tailscale ip -4)/" deploy/release/bok-release.socket > ~/.config/systemd/user/bok-release.socket
systemctl --user daemon-reload
systemctl --user enable --now bok-release.socket
```

Grant `tag:bok-deploy` only TCP 18746 to the server. Check for overlapping wildcard grants.
Restrict the federated identity to the owner, repository, actor, workflow, push event and main
branch. Store its ID, audience and server IP as `BOK_TS_CLIENT_ID`, `BOK_TS_AUDIENCE` and
`BOK_RELEASE_IP` in Actions. Enable the variable last. Anyone able to change the code that
ships on main could read service data. Protect the account and review changes before pushing.

### Check and recover

- On the server, run `readlink -f ~/parallax`, `systemctl --user list-units 'parallax*'`
  and `journalctl --user-unit='bok-release@*' -n 30`. Check the authenticated status and sync
  timestamps as well. The private metrics endpoint reports active chats, background tasks,
  pending and working attention items and stopped sources. No user content is needed.
- A busy server leaves the current version running. Rerun the failed GitHub job once idle.
  A superseded run leaves the newer push to finish. A stopped login needs account repair
  before restart. Repeated crashes are rate limited.
- Pause new deployments with `gh variable set BOK_DEPLOY --body false` from the repository.
  To revert after a successful deployment, revert the offending commit on main and push
  through checks. To roll back locally while the API is still responsive, pause deployments,
  verify no work is active and inspect
  `~/.local/share/bok-releases/previous` before using the local recovery command below.

```sh
cd ~/.local/lib/bok-release
flock -n ~/.local/share/bok-releases/.lock python3 - <<'PYTHON'
import release as r
previous = (r.ROOT / "previous").resolve(strict=True)
r.require(previous.parent == r.ROOT and previous != r.LIVE.resolve())
r.require(r.idle())
r.activate(previous, r.services())
PYTHON
```

## Backups

For an offline copy, stop the API, watchers, worker, timers and imports. Copy the entire
private data directory with permissions intact. A SQLite backup alone omits credentials,
sessions, settings and notebook files. Test restoration in isolation with connectors disabled.
Check database integrity and open representative records. Phone-only data is separate.

Optional notebook backup needs a dedicated private GitHub repository, GitHub CLI and SSH
credentials. Set `PARALLAX_MEMORY_REPO=owner/repository` in `service.env`. Install
[parallax-memory.timer](../deploy/parallax-memory.timer) alongside the services, reload
systemd and enable it. It checks every five minutes and pushes committed notebook revisions.

## Private Linux monitoring

[Monitoring](../deploy/monitoring) runs on the Linux host independently of the Studio. The three
containers use Docker Compose with host networking and bind to loopback only. Grafana trusts the
local Tailscale Serve proxy for the server owner's login. It disables anonymous access, password
login and automatic registration. Treat processes on the Linux machine as trusted. Never proxy
Grafana through a public endpoint.

Copy the tracked monitoring files into `~/.local/share/bok-monitoring` outside the release
directories. The host must use the default Bok data directory, have one untagged Tailscale owner
and have Docker Compose available. Keep the install directory private. Run the following as
the service user inside that directory.

```sh
umask 077
python3 prepare.py
python3 dashboards.py
docker compose config --quiet
docker compose run --rm --no-deps --entrypoint /bin/promtool prometheus check config /etc/prometheus/prometheus.yml
docker compose up -d
tailscale serve --bg --https=8443 http://127.0.0.1:3000
```

Check that the port is free first. The API reads the independent `metrics.token` at startup.
Prepare it before the first checked deployment, or restart the API after checking for active
work. The token authorizes only GET /metrics. The collector never receives the owner bearer key.
Grafana opens on the Linux host's private HTTPS name at port 8443. Both devices must sign in
to Tailscale with the same owner account. The overview links to Intelligence, Background and Linux.

Prometheus scrapes every 15 seconds. It retains up to 365 days with a 15 GiB size
limit. The first limit reached removes older blocks. Check actual usage after adding
model series and leave space for compaction. A missed scrape can lose the last
increments before a restart. These measurements are for operations and estimates.

- The API exports its model counters and service health at the authenticated endpoint.
  The attention unit sets `BOK_WORKER_METRICS_PORT=18748` for its own loopback model
  exporter. Leave that port off Tailscale Serve. The worker target is down when the
  attention service is disabled.
- Model metrics cover requests served by the API and the background worker.
  The standalone `research` command does not export metrics.
- Intelligence shows final request results separately from attempts. Rejected
  candidates still contribute to token and cost estimates. Cached input already
  contributes to total input. Cost is absent without a valid price and usage data.
  A model name outside the bounded provider catalogue appears as `other`.
- Raw counters restart with each long-running process. Hourly panels compute
  increases per target before summing. A first sample is a baseline, so sparse calls
  may only show up on raw counters. SQLite usage rows from older releases are not
  imported. Task health checks every 30 seconds detect exits or missing supervisor
  reports. They cannot prove that an individual task is making progress.

Monitor changes are operator-installed. After deploying the matching Bok release,
copy the tracked monitoring files again and repeat the setup through Compose.
Recreate Prometheus when changing scrape targets or retention
(`docker compose up -d --force-recreate prometheus`).
Verify the `bok`, `bok-worker` and `linux` targets on Linux and check both the
Intelligence and Background dashboards. For rollback redeploy the previous files
and repeat the same steps, preserving data and credentials. To stop monitoring,
remove only the 8443 route with `tailscale serve --https=8443 off` and run `docker compose down`
inside the monitoring directory. Data and credentials remain on disk. Leave the phone route alone.

For a private diagnostic on Linux, use `journalctl --user-unit=parallax.service -o cat`.
The generated X-Request-ID is also the operation field on structured chat events. Model timing,
tool result categories and command exit codes omit messages, arguments and output. Native Codex
timings break down initialization, model listing, thread creation and wait for text. The last stage
can include tool use. Full shell permissions are independent of monitoring.
