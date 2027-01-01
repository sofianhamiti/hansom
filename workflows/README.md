# What works with Hansom?

Pick a job you want to do. Each result applies to the named workflow, app version where recorded, and test method. An app missing from this page has no published result here.

| App | Workflow | Result | What someone checked |
| --- | --- | --- | --- |
| TextEdit | Replace selected rich text and preserve the text around it | Passed in a native edit test | Hansom’s edit command replaced a passage in a disposable document. Reading the document back confirmed the replacement and the adjacent bold heading. The test supplied the command directly. |
| TextEdit with Claude Code or Codex | Let an assistant replace one selected passage after approval | Passed in a scripted host test | Both actual CLI clients used the signed Hansom app. The full document matched afterward. The test supplied the tool calls and clicked the approval button. A conversation with a live model still needs a report. |
| Excel 16.115.3 | Fill an already selected rectangle of cells in one operation | Manual paste required in this test | Excel exposed the active cell but not the selected rectangle. Hansom could offer rows to copy. We did not verify a completed paste into Excel. |
| Numbers 14.5 | Fill a selected 2 × 2 range | Partly tested | Hansom could see the table. A single-cell check ran. We have no completed native 2 × 2 paste to report. |
| PDF.js 4.10.38 in a browser | Open a PDF at its printed page label | Passed in a headless browser test | The signed Hansom helper reached M-7 and G-4 in two different PDFs, with or without a hint. The headings and displayed pages were checked. This used an automated browser bridge. The macOS Preview app is untested here. |
| Apple Notes | Update a checklist while preserving its other items | Untested on this build | A run on a disposable note would help. |
| PowerPoint | Change one slide title and keep the layout | Untested on this build | A run on a disposable deck would help. |

These results are from the **local 0.1.28 build, tested on December 31, 2026**. The [native assistant test](../app/Tests/NativeHostPilot.swift) checks the host edit through Hansom’s Mac worker. Reports for downloaded releases are welcome. Please include the version you used.

A follow-up trial used the development helper with an optional PDF.js guide. It found both printed labels and returned both correct headings with the guide on and off. Each run took two actions. We have no measured speed or accuracy benefit for that guide.

## Tested with the published 0.1.34

These two were run with the [published 0.1.34](https://github.com/sofianhamiti/hansom/releases/tag/v0.1.34), installed from its signed DMG, on January 1, 2027. The Mac has Apple silicon and macOS 26.7.5. Each is one run with a live model, given to Hansom the way an assistant gives it a task (`do_task`).

| App | Workflow | Result | What someone checked |
| --- | --- | --- | --- |
| Apple Notes 4.13 | Mark only the middle one of three unchecked items as done | Passed in 26 seconds, with no manual step | It was a checklist of its own. A separate picture of the window showed only the middle item checked. Reading the note back another way found all three lines unchanged and in order. |
| Excel 16.115.3 | Fill the already selected B2:C3 of an inventory with Pencil, 12 and Eraser, 5 | Manual paste required, after 12 seconds | Hansom returned the exact rows, separated by tabs, and asked for a manual paste. The saved workbook still had all four cells blank. After one manual paste, the saved workbook was opened again another way: it had the four values, the numbers as numbers, and the four cells checked around them were unchanged. The 12 seconds end where the manual paste begins. |

One run shows that it can work, not how often it does. The table at the top is from an older build and stays as it was, also where it says that Notes was untested.

## Try one and tell us

Use a sample document you can share. For example, put a bold heading above two short paragraphs in TextEdit, select the first paragraph, and ask Hansom to replace it with two lines. Check the replacement, the bold heading, the second paragraph, and whether Hansom’s reply matches what happened.

[Report a workflow you tried](https://github.com/sofianhamiti/hansom/issues/new?template=workflow.yml) · [Suggest a job you’d like someone to test](https://github.com/sofianhamiti/hansom/issues/new?template=idea.yml)

One attempt is worth reporting, including a failure or a time you took over. Start with invented content and share only what you choose. A short description is enough.
