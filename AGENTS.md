# Bok

Keep Bok quiet, useful and easy to understand. Preserve what already works. Every extra step or control should earn its place.

The Mac Studio and its local models are the owner's personal, trusted setup. Local inference has no per-call cost or privacy concern for the owner. Use the full relevant personal context when it helps. The models can be less capable than hosted models, so judge them on the task. Keep private context out of public searches, hosted research and logs.

- Follow the stop rule in `../AGENTS.md`. Protect existing work and private data. Keep personal details out of Git, logs, examples, tests and screenshots. Never send messages or activate live accounts during testing.
- Keep business rules in Python and interaction in Swift. Use one current API and update both ends together. Report failures honestly. Never silently switch providers or present stale data as current. Leave missing Health readings blank.
- Keep the restrained dark appearance. Use native controls and reuse `ios/Design` and `ios/Logic`. Check accessibility and try shared controls in Design Lab.
- Test the whole affected experience, including failure. Distinguish simulator checks from device results. Commit early and often. Make a small, self-contained commit as soon as each working change passes its checks. Include the dependencies and tests it needs. Before pushing, verify the committed version from a clean checkout so local edits and untracked files cannot hide missing dependencies.
- Commit only your changes with a short conventional title and a body explaining why. Omit tool attribution.

See `docs/engineering.md` for implementation and testing, and `docs/deploy.md` for installation.
