# Parallax

Keep examples, tests, screenshots and commit messages free of real personal data, account names,
private network details, identifiers, credentials and customer correspondence. Never send messages.
Keep installation settings and personal data outside version control. Never enable a live connector
as a side effect of building, browsing, testing or starting the public example.

## How to work

- Keep this single-user app simple. Solve the current problem. Keep one-off code local. A second
  use can stay local too. By the third, consider sharing the rule if the uses should change together.
  Share a real design decision or source of truth as soon as it exists. Avoid speculative layers.
- Compose small pieces. Keep calculations and decisions testable apart from storage, network and
  device effects where practical. Give each shared fact or constant one owner. Python owns business
  rules. Swift owns presentation, interaction, accessibility and device APIs.
- Use state machines, dependency injection, extra interfaces, formal invariants or contract suites
  only for a concrete problem that warrants them. Keep the current API documented and update both
  ends together. When data formats break, migrate directly to the new format. Do not maintain
  compatibility paths, parallel schemas or old clients.
- If a required dependency or permission is unavailable, stop that feature and say what is missing.
  Never silently substitute another provider, infer success or show stale results as current.
  Leave unavailable Health readings blank. Keep unrelated features independent.
- Use simple validation, atomic writes and safe retries where a real operation needs them. Record
  useful errors, latency, model usage and costs when known, without private content. Keep interaction
  fluid and investigate observed delays. Defer recovery projects, exports and extra AI frameworks
  until requested.

## iPhone design

- Use the shared design system in `ios/Design` and `ios/Logic`. Name tokens by purpose for colours,
  type, spacing, shapes, materials, motion and feedback. Check existing roles and components before
  adding any. Share a component across screens when its behaviour and meaning match. Keep distinct
  roles independent even when their values coincide.
- Maintain the dark, restrained appearance. Compose with native controls. Keep navigation anchored,
  transitions interruptible and microinteractions consistent. Tie haptics to intentional actions.
  Respect Dynamic Type, VoiceOver, contrast, hit areas, Reduce Motion and Reduce Transparency.
- Use the actual shared controls in the Design Lab catalogue. Exercise relevant states, long inputs
  and accessibility settings. Review interaction on the simulator and use a device when the behaviour
  requires one. No visual regression suite.

## Before finishing

Run focused checks for changed behaviour, including meaningful failures. Keep fixes proportional.
Review the affected flows, say what was tested and distinguish simulator results from device checks.
Use a concise conventional commit with a body explaining why. No tool attribution.

## Missing requirements

Stop immediately if any required file, input, capability, tool, permission, access or connection is
missing or cannot be found, or if a restriction blocks the work. State exactly what is blocked,
why, what changed and what is needed to proceed. Ask for the specific missing upload if applicable.
Do not substitute, commission a substitute, work around it or continue with a fallback.
Wait until resolved or the user explicitly changes the request. Include this same rule in all
instructions for other chats or agents.
