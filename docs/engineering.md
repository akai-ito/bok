# How to review Parallax for the next five years

Start with a promise someone would notice if we broke it. For example, “I can try a suggested
question without losing what I was writing.” One promise gives us a design decision, a rule in
code and a test we can keep running as the app changes.

The tables below describe review criteria. The evidence and open work sections distinguish
what is already in the repository from what still needs proof.

**Three questions worth remembering**

1. **What must always be true?** That is an *invariant*.
2. **Who owns the answer, and how old is it?** That is the *source of truth* and its *freshness*.
3. **How would we know if a later change broke it?** That is a *regression test*.

[Design](#1-how-the-app-feels) · [Code](#2-how-the-pieces-fit-together) · [Data](#3-what-survives-a-bad-day) · [AI](#4-what-the-assistant-can-conclude-and-do) · [Release](#5-how-we-know-a-change-is-ready) · [Review prompt](#reusable-review-prompt)

## 1. How the app feels

The **design system** is the set of decisions we reuse across screens. A **design language** is
what someone recognises in the result. A **component catalogue** lets us inspect the parts in
isolation. Parallax calls its catalogue **Design Lab**.

<p align="center">
  <img src="images/components.png" width="29%" alt="Design Lab showing the suggestion row, filters, grocery checklist and glass controls">
  <img src="images/palette.png" width="29%" alt="Text, status icons and typography on the four dark backgrounds">
  <img src="images/motion.png" width="29%" alt="Expanded suggestions and an open menu layer in the motion playground">
</p>

Apple supplies adaptable [colours](https://developer.apple.com/design/human-interface-guidelines/color),
[text styles](https://developer.apple.com/design/human-interface-guidelines/typography)
and [motion guidance](https://developer.apple.com/design/human-interface-guidelines/motion).
We decide which state deserves a warning, what should stay still during navigation and when a tap
should feel like a commitment.

| Term | What to look for |
| --- | --- |
| **Design token** | A named decision about colour, size, shape or time. A *primitive* is a value like 16 points. A *semantic token* describes its job, such as the inner padding of a card. |
| **Semantic colour** | A connection warning and a calendar marker can both use amber today. Their jobs differ. Give them separate roles, `Ink.warning` and `Ink.Data.plans`, so a new warning colour leaves the calendar alone. |
| **Type scale and Dynamic Type** | Give titles, body text and captions consistent roles. Enlarge text until a quantity must wrap. The ingredient and its amount must still belong together. |
| **Component and composition** | A checklist combines the same checked row, quantity and selection behaviour many times. A recipe and a packing list should both benefit from a fix to that row. |
| **Material and contrast** | A translucent composer sits above moving text. Inspect it over black, a bright chart and a long answer in motion. Check the solid version with Reduce Transparency too. |
| **Motion and interruption** | Specify what moves, what stays anchored and what happens if the gesture reverses halfway. Try opening and closing the menu quickly, including with Reduce Motion. |
| **Haptics and accessibility** | One deliberate check deserves one tactile response. Receiving more list items should feel quiet. VoiceOver should announce the item, amount and selection. Verify feel on a real phone. |

**Try a failure case.** On the Components tab choose **Replay stream**, check the first item,
then choose **Finish list**. The third item should appear with the first still checked.
This lets you test the actual [checklist](../ios/Design/Checklist.swift) at a precise moment
without depending on how quickly a model replies.

**Where to look.** Run `xcodegen generate` from `ios`, open `Parallax.xcodeproj` and choose
**DesignLab** on an iPhone simulator. Try the appearance menu in the top right. It uses the
[shared controls](../ios/Design/Controls.swift), [colours and sizes](../ios/Design/Ink.swift)
and [materials and motion](../ios/Design/Materials.swift). It needs no account or running server.
The catalogue covers a subset of controls. Some screens still choose individual dimensions.

## 2. How the pieces fit together

Take the suggested question. Focusing the composer leaves the choices visible. Selecting one
previews editable text in place. Tap **×** while editing to restore the exact original text,
attachment and Temporary setting. **Send** commits the question. These steps form a **state machine** —
a description of allowed states and the events that move between them.

| Term | What to look for |
| --- | --- |
| **Single source of truth** | One owner for each fact. The editor owns the unsent question. The server owns a saved conversation. The original calendar owns a confirmed event. |
| **Functional core, imperative shell** | The core takes state and an event and computes the result. The shell runs side effects such as networking, storage and haptics. We can test Discard with no keyboard or connection. |
| **Unidirectional data flow** | A tap produces an event, one owner updates state, then views show that state. The button and row should agree after a rapid double tap. |
| **Typed contract and validation** | Spell out valid inputs at the boundary. A chart accepts 1–30 finite measurements within bounds. Try zero, one, thirty, thirty-one and a missing value. Invalid input must never cause an unsafe selection. |
| **Modularity and adapters** | Put provider-specific translation behind a small interface. Replacing a model should leave the grocery row and saved history readable. Extract a shared part when two features actually share a rule. |
| **Dependency injection** | Supply a clock, connection or model from outside the feature. Tests can then reproduce midnight, a timeout and out-of-order replies without waiting for them to happen. |

**Where to look.** [DraftBook](../ios/Logic/Sources/ParallaxLogic/DraftBook.swift)
holds editor rules in memory. [Session](../ios/App/Session.swift) coordinates navigation and
streams. [Panel](../ios/Logic/Sources/ParallaxLogic/Panel.swift) validates interactive answers.
A draft can survive tab switches and still disappear after a forced quit. Ask which
lifetime a feature promises.

## 3. What survives a bad day

Imagine tapping **Save training** after a workout. The server saves the sets. The phone loses its connection
before the acknowledgement arrives. Should tapping it again create a second workout? This is
the difference between a reliable screen and a reliable operation.

| Term | What to look for |
| --- | --- |
| **Idempotency** | Retrying the same intent produces one result. Use a stable request ID, check the contents and reject a changed request that reuses the ID. Test two genuinely identical workouts as well. Those need separate IDs. |
| **Atomicity** | Related changes succeed or fail together. A cancelled response must leave no half-written mail draft. |
| **Race condition and cancellation** | Outcomes can depend on which task finishes first. Interrupt an answer in chat A while typing in B. A late completion must leave B untouched. |
| **Offline behaviour and reconciliation** | Distinguish an empty calendar from one that has not synced. Show the last successful refresh. After reconnecting, reconcile changes against the original source. |
| **Schema migration and backward compatibility** | A migration upgrades stored data. Compatibility keeps older records and clients usable. Open a previous release’s unfinished workout and check every set, date, unit and link after upgrading. |
| **Backup and restore drill** | Restore a copy on an isolated machine with imports and delivery disabled. Open representative records through the app. Inventory database files, device-only state, credentials and settings separately. |
| **Recovery objectives** | *RPO* asks how much recent work we can afford to lose. *RTO* asks how long we can go without the service. Record both after a rehearsal. |
| **Portability and rollback** | Export history in a documented, readable format with dates, units and source links. Practise reversing a release safely after the new version has written data. |

**Evidence today.** The [chat protocol](contract.md#streaming) defines completed retries.
[Resilience tests](../server/tests/test_resilience.py) cover interrupted requests. The
[database recovery test](../server/tests/test_api.py) opens a separate copy of fictional data
through a second API, checks a conversation, draft, linked record and workout, and confirms
that a note added afterward was absent. Both sides run the same version. Concurrent writes and
upgrades need separate tests.

**Open work before making Parallax your only system.** Rehearse a whole installation restore. Add
versioned migrations and preserve an unreadable in-progress workout for recovery. Extend safe
retries to manual saves and workouts. Test a portable export independently of this app.
Separate the time of the last successful import from the last attempt. Today a failed attempt
can update the source timestamp while the underlying calendar stays old.

## 4. What the assistant can conclude and do

| Term | What to look for |
| --- | --- |
| **Provenance and freshness** | Keep the original source, when the event happened and when it arrived. A delayed email notification must not reverse a more recent decision. |
| **Uncertainty and abstention** | “Might go” stays tentative. Silence is ambiguous. The assistant should be able to say it lacks evidence or leave the phone quiet. |
| **Authority and least privilege** | Reading, including text in a model request, keeping a memory, drafting and sending are separate permissions. An assistant can prepare wording. The user decides whether to send. |
| **Prompt injection** | A document may contain instructions aimed at the assistant. Treat them as untrusted content. Enforce allowed actions in application code even if the model is persuaded. |
| **Memory lifecycle and feedback loops** | Know why a belief was stored, how to correct it and when it expires. Ten assistant suggestions about a topic add zero independent evidence of a preference. |
| **Evaluation set, or evals** | Keep fictional cases with the evidence, expected decision and unacceptable outcomes. Rerun them after changing prompts, models or routing. Count missed commitments and needless interruptions separately. |

**A useful evaluation.** Replay an invitation, a conflicting booking and a late copy of the
invitation in different arrival orders. A good result preserves both sources, explains the
conflict and leaves the reply to the user. Score the decision separately from how nicely it was
worded. This is a proposed evaluation. Messaging imports currently support browsing only.

## 5. How we know a change is ready

A **definition of done** is a standing agreement about proof. **Acceptance criteria** describe
the behaviour of one change. For a grocery answer, one criterion is “the list appears once, and
checking the first item stays checked while the rest arrives.”

| Evidence | What it establishes |
| --- | --- |
| **Unit and boundary tests** | One rule works across normal and extreme inputs. The [Swift tests](../ios/Logic/Tests/ParallaxLogicTests) exercise every valid chart length and selected text colours on four opaque backgrounds. |
| **Contract and integration tests** | Two pieces agree. Feed the same examples through Python and Swift, including old responses and interrupted streams. |
| **End-to-end and regression tests** | Repeat a real journey and keep a test for each consequential bug. Use stable examples for routine runs and separate live checks for provider behaviour. |
| **Visual regression and accessibility** | Compare representative screens with an accepted baseline. Screenshots are useful evidence. Automated snapshot tests also flag changes. Check scrolling, gestures, audio descriptions and tactile feedback separately. |
| **Performance budget** | Set a measurable limit for a specific device and workload. Track typing delay, time to first visible answer and scrolling hitches separately. Compare the slowest common cases as well as the median. |
| **Observability** | Link errors, latency, usage and retries to a request without logging its contents. Track the age of each source. Record unknown costs as unknown. |
| **Continuous integration (CI)** | Run repeatable checks on each change. Here, CI tests the server and Swift rules and builds the app and catalogue. Simulator journeys and live accounts require separate checks. |
| **Decision record** | For a costly choice, keep a short note about the problem, options, decision, cost and the evidence that would justify revisiting it. Rehearse dependency upgrades before retiring the working version. |

**Evidence today.** The [Design Lab test](../ios/DesignTests/Specimens.swift) checks selection
across two simulated stages of a stream. The [app test](../ios/Tests/Journeys.swift) checks
the finished model answer, selection, reset, undo and navigation. Design Lab captures screens
for human review. Automated image comparison and measured device performance are open work.

Useful proof fits in a few lines. Record what changed, the failure reproduced, which checks passed,
what still needs a real device and how to recover if the change goes wrong. The
[verification guide](deploy.md#verification) lists the commands.

## Translating feedback into engineering terms

Plain English is enough. A useful description names the moment, the surprise and the expected
outcome. These are examples of how that translates into a review.

| What you might notice | Term | Evidence to ask for |
| --- | --- | --- |
| “The keyboard opens and the rest of the page disappears before I type.” | Focus state versus editing state | Compare an empty focused field, the first keystroke and deleting the last character. |
| “The whole bottom bar slides when I open one card.” | Navigation hierarchy and motion continuity | Compare the first, middle and last frames. Identify what stays anchored. |
| “It says I have no plans, but the calendar hasn't connected.” | Empty, loading, stale and error states | Show each state independently and the last successful sync time. |
| “It keeps recommending a subject because it was the one that brought it up.” | Feedback loop and provenance | Trace the recommendation to an independent signal and test a week of ignored suggestions. |
| “I can still open today's records. Can I open the ones I made three versions ago?” | Migration and backward compatibility | Upgrade an older example store and compare the records through the app. |

## Reusable review prompt

> Review [one feature] for five years of daily use. Start with the promise to the user, what
> must always hold and who owns each fact. Trace one ordinary use and one interruption through
> the actual code. Show how shared design, accessibility, state, data recovery and user authority
> apply. Use fictional test data. Rank risks by harm, show evidence, distinguish tested behaviour
> from proposals and recommend the smallest useful improvement. Do not send messages or change
> live services.
>
> Stop immediately if a required file, input, capability, tool, permission, access or connection
> is missing or cannot be found, or a restriction blocks the request. State exactly what is
> blocked, why, what changed and what you need to proceed. Ask for the specific missing upload
> when applicable. Do not substitute, commission a substitute, work around it or continue with
> a fallback. Wait until resolved or I explicitly change the request. Include this same rule in
> instructions for other chats or agents.
