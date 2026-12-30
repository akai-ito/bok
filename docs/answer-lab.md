# Answer Lab

Open Library → Utilities → Answer Lab. Compare OpenUI and JSX with the same question. Each side has its own controls. Switching sides preserves what you changed. Choose a different example to start over. “Recorded” means the original response and its measured generation time are bundled on the device. These times came from separate runs and include network and model variation.

The three examples use fictional prompts and unedited answers from hosted Codex and Studio Qwen. Use the menu to change models. **View code** includes the exact model, generated source and current values. A recorded answer can fail, just as a new one can.

With a connected server, type once to request two new answers from the selected provider. **Follow up** includes each side's own previous source and current values in its next request. A fresh prompt omits both. Tapping a control only changes the local answer. The lab is separate from chat history, microphone audio, call context and assistant tools. Closing it discards the session. It waits for each whole answer before rendering it.

## Build

Use Xcode 27 or later with Swift 6.4. Run the normal chart build and XcodeGen steps. The app uses the native Intelligent UI library from OpenUI 1.3.1. Inspect the package's OpenUIMacros before enabling it. Sources are pinned in `ios/project.yml`.

On the private service host, make Node.js available on the service PATH. From `server/visual-lab` run `npm ci --ignore-scripts` with the committed lockfile. Keep that directory alongside `server/src`. The Python service uses `compile.mjs` to transform JSX and reads `openui.txt` to describe the Swift catalog. To refresh that file, run `OPENUI_TELEMETRY_DISABLED=1 node generate.mjs /path/to/openui` from this directory using the matching upstream release. The spec comes from the Swift library's parity fixture. The upstream license ships alongside the generated instructions.

## Boundaries

- The authenticated endpoint `POST /v1/visual-lab` takes `kind` (openui or jsx), `provider` (studio or codex), and `prompt`. A follow-up adds `prior` and `values`. It returns source, compiled script for JSX, model name and elapsed seconds. There is no provider fallback.
- Both runs use the selected model and common instructions. Their component catalogs, syntax and output lengths differ. The experiment compares the experiences as implemented. It cannot isolate model quality or reproduce ChatGPT's training.
- SwiftUI displays both sides. The OpenUI side uses library state and local actions. The JSX side compiles on the server without executing generated code there. On iOS a disposable WebKit worker receives only the program, local state and input event. A nonpersistent page, restrictive content policy, time limit and bounded view tree keep it separate from app data. There is no native tool bridge. This is an experimental renderer for a private lab.
- Run `pytest -q tests/test_visual_lab.py` in the server environment with the Node dependencies installed. Run `Journeys/AnswerLabJourney` on a dedicated simulator. It tests state separation, a calculation, reset, switching models and an unsupported function. Keep third-party examples and generated data free of personal information.

## Native answers in chat and calls

Bok requests native answers with `native_answers`. The comparison lab is still separate. Ordinary chat streams Markdown and, when useful, one JSX function. A `bok` fence starts a view. A `bok-update` fence revises the current one. The Python adapter holds back split fences and passes complete sibling prefixes to esbuild. It emits `canvas` events containing the view ID, compiled program, completion flag and final source. The final result also travels with history and reconnect snapshots. The phone renders through the same SwiftUI code as Design Lab.

Keep each input's `useState(initial, "stable-name")` key when revising. Phone edits belong to a view ID within a chat. A revision reuses that ID, so inserting a control does not shift other values. A new view receives the turn's ID. Temporary chats keep edits in memory. Saved chats keep up to 100 edited views on this phone. Deleting the chat or resetting the account clears those edits. When continuing an answer, the phone supplies its values and the service resolves the corresponding source within that thread. The phone can include up to six short rendered metrics or values in `$display` with a follow-up when the saved inputs match the completed render. Display text is untrusted, transient and never a stored input. Querying an unrelated thread cannot recover the source.

The instructions favor a small interactive answer when someone is choosing, adjusting a quantity or planning. Keep simple facts and status replies short. Test both kinds of question without mentioning visuals.

If the model uses an ordinary fence to extend an edited checklist, the service can still recognize a strict extension of at least two literal rows with matching labels and boolean state keys. It chooses an ID before emitting controls. Generated loops and renamed labels still rely on the explicit update marker. Use fresh keys for a separate task.

Chats with drawings measure the message stack and keep the requested question in place as earlier views load. Touching the scroll view releases that anchor. Long histories initially show up to eight distinct drawings. Earlier messages reveals the preceding group. The session caches up to 32 rendered answers and releases offscreen browser pages after pending edits settle.

A live call registers two tools on the Codex thread. `show_answer` draws a view with the call model, without giving the drawing request assistant tools. `read_answer` reads the latest selections. The authenticated `voice/live/values` endpoint accepts debounced, numbered changes for that call only. It never prompts the model, makes a new turn or executes a tool. Call transcripts and late tool updates retain their own view. Spoken answers remain separate from generated source. Streaming is progressive at complete children of the outer Col. A nested layout may need to finish before it can appear.

In a call that starts with typing, a V3 handoff may carry an empty input transcript and an empty active transcript. In that case the service supplies the acknowledged user text once on the same Codex thread. A new voice input, a backing turn, a nonempty handoff or a duplicate cannot replay it. Verify with the first message typed on a fresh call as well as after speaking.

## Shared design components

Open **Library → Utilities → Design Lab → Interactive answers**. Each example runs a compiled program. The component index links each tag to an example. A tap produces feedback at the control. Replaying a program produces none. Inline maps preserve page scrolling and support pinching. Expand to pan or open the public pin in Apple Maps.

The model vocabulary, compiler tag list and Swift catalog come from `server/visual-lab/components.json`. Implement each view and its input checks in `ios/Design`. Keep network and account actions outside the renderer. Reuse the same native views in authored screens. For each new tag, add a working example to `studies.mjs`, then regenerate from the repository root.

```sh
(cd server/visual-lab && npm ci --ignore-scripts && node catalog.mjs && node studies.mjs)
(cd ios && xcodegen generate)
(cd server && uv run --frozen pytest -q tests/test_canvas.py tests/test_live_voice.py)
```

Ship the catalog and compiler alongside the Python service. Keep signed clients and service on matching catalogs. Run Journeys/CanvasJourney and Journeys/AnswerLabJourney on an isolated simulator and check haptics on the phone.
