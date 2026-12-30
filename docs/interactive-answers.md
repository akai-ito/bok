# Interactive answers

## Build

Generate the project with XcodeGen and use Xcode 27 or later. On the private service host, put Node.js on the service PATH. In `server/visual-lab`, run `npm ci --ignore-scripts` using the committed lockfile. Keep this directory alongside `server/src`. The compiler transforms JSX without executing it. On the phone, an isolated WebKit worker receives only the program, local state and input event. It has no native tool bridge.

## Native answers in chat and calls

Bok requests native answers with `native_answers`. Ordinary chat streams Markdown and, when useful, one JSX function. A `bok` fence starts a view. A `bok-update` fence revises the current one. The Python adapter holds back split fences and passes complete sibling prefixes to esbuild. It emits `canvas` events containing the view ID, compiled program, completion flag and final source. The final result also travels with history and reconnect snapshots. The phone renders through the same SwiftUI code as Design Lab.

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

Ship the catalog and compiler alongside the Python service. Keep signed clients and service on matching catalogs. Run Journeys/CanvasJourney on an isolated simulator and check haptics on the phone.
