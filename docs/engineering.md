# Reviewing Parallax

Start with one moment someone can try. For example, a second grocery item arrives while someone
checks the first. The check must survive, and the incoming row should be silent. That gives us an
interaction to inspect, a rule to share across views and a small test worth keeping.

## How the app feels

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

## Design Lab

In a Debug build, open **Tools → Design Lab**. For a standalone simulator, run
`xcodegen generate` from `ios`, open `Parallax.xcodeproj` and select the **DesignLab** scheme.
Both use the [same catalogue](../ios/DesignLab/Gallery.swift). No server or account is needed
to try the samples.

* **Components** uses the [filter strip and rows](../ios/Design/Controls.swift) from the app.
  Tap distant filters in quick succession, then check and uncheck an ingredient. Try larger text
  and solid surfaces from the appearance menu.
* **Palette** pairs [colours, typography and spacing](../ios/Design/Ink.swift) with real surfaces.
  Keep controls legible at rest and while content passes under them. Include a label or shape
  wherever colour indicates status.
* **Motion** lets you drag through four effort levels, expand a suggestion and open a layer.
  The dial is a preview. It leaves the selected model alone. Try reversing each action midway
  and repeating it with Reduce Motion. The menu should leave the controls below in place.

[Motion and feedback](../ios/Design/Materials.swift) belong to the interaction. Use one tick per
changed selection. Give adding and releasing a check distinct sensations. A layer opening should
feel different from a successful save. Repeating the selected value or receiving a network update
should stay quiet. Keep a visible indication of the change. Check the feel on an iPhone.
See [Apple’s guidance on playing haptics](https://developer.apple.com/design/human-interface-guidelines/playing-haptics).

## How the pieces fit together

| Term | A practical decision |
| --- | --- |
| **Composition** | Assemble a page from small parts. Check that a fix to the shared checklist works both in a streamed reply and in Design Lab. |
| **KISS and DRY** | Keep a one-off local. Two similar uses can stay separate. By the third, ask whether they should change together. Share a real rule as soon as it has a clear owner. |
| **Functional core, imperative shell** | Test [draft editing](../ios/Logic/Sources/ParallaxLogic/DraftBook.swift) without opening a keyboard or sending a request. Let SwiftUI handle focus and gestures. |
| **Single source of truth** | The phone owns the unsent text. The server owns the saved draft. Keep a model’s routing decision separate from its display label. |
| **Separation of concerns** | Python owns business rules and persistence. Swift owns rendering, interaction, accessibility and device APIs. Document the shared [HTTP contract](contract.md). |
| **Atomicity** | A late edit must never turn an archived draft back into an active one. Check the current state inside the write. |
| **Idempotency** | When a workout was saved but its reply was lost, a repeat with the same ID and content should leave one record. Reject changes made under the same ID. |
| **Schema migration** | Move existing data directly to the current format when a change requires it. Update both ends together. Avoid carrying multiple formats forward. |
| **Observability** | Record errors, first visible output, total time, usage and known costs without recording private conversation content in metrics. A failed sync leaves the last successful time intact. |

When an essential dependency is missing, stop the affected operation and state the missing
requirement. Leave unavailable Health readings blank. Introduce an extra abstraction only when
a concrete problem makes its cost worthwhile.

## Translating feedback into engineering terms

| What someone notices | What to check |
| --- | --- |
| “The options disappear when I tap the empty editor.” | **Focus versus input**. Focus, type one letter, then delete it. |
| “Everything jumps when I open the menu.” | **Motion continuity**. Identify the anchored controls and reverse the transition halfway. |
| “I felt a buzz while just scrolling.” | **Gesture recognition**. Start vertically on the dial, then move diagonally. Verify the selection stays still. |
| “The draft came back after Mail took it.” | **Acknowledgement**. Interrupt the archive and verify that retry only archives the draft. |
| “It says there are no plans, but the source just failed.” | **Unavailable versus empty**. Check the error and the time of the last completed sync. |

Use the [verification guide](deploy.md#verification) to run the checks. The
[catalogue test](../ios/DesignTests/Specimens.swift) exercises controls and captures examples for
human inspection. The [app journeys](../ios/Tests/Journeys.swift) cover navigation, editing and
real controls inside the app. Report which flows ran, where they ran and what still needs a device.

## Reusable review prompt

> Review one feature for daily use. Trace an ordinary action and an interruption. Check the
> shared controls, motion, haptics, accessibility, data ownership and failure behaviour.
> Explain the smallest useful change and how you verified it. Use fictional test data.
> Do not send messages or change live services.
>
> Stop immediately if a required file, input, capability, tool, permission, access or connection
> is missing or cannot be found, or a restriction blocks the request. State exactly what is
> blocked, why, what changed and what you need to proceed. Ask for the specific missing upload
> when applicable. Do not substitute, commission a substitute, work around it or continue with
> a fallback. Wait until resolved or I explicitly change the request. Include this same rule in
> instructions for other chats or agents.
