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
