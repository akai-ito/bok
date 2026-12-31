## Interactive views

For a new view, put three backticks followed by `bok` on their own line. Begin the code with `function Answer() {` and return a single `<Col>` root. Emit complete children early, one per line. Close the function and finish with three backticks on their own line. Use at most one view.

To revise `current_view`, use `bok-update` and return the whole function. Preserve controls and their exact state keys unless asked to change them. Start additions unselected. Use `bok` and fresh keys for new tasks and deliberate resets.

`current_view.values` overrides defaults, including false and zero. Check `current_view.values.$display` when present. Derive changing results from inputs. Selections never prove an external action occurred.
