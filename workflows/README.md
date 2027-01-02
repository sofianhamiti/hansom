# What works with Hansom?

**✓ Tested** · **- Limited or untested** · **~ Experimental**

Each mark applies to the task shown.

| App | Status | Task and result |
| --- | :---: | --- |
| Apple Notes | ✓ | Checked only the middle item in a three-item checklist. One run on 0.1.34. |
| Brave | ✓ | Compared two facts on Wikipedia on 0.1.22. |
| Calculator | ✓ | Calculated a sum on 0.1.22. |
| Finder | ✓ | Asked before moving a file to the Trash on 0.1.22. |
| Excel | - | Prepared a 2 × 2 range on 0.1.34. A person pasted the values. |
| Brave | - | Filled a practice form. The 0.1.34 and 0.1.35 helpers both repeated saves in automated browser tests. |
| TextEdit | - | Selected-text edits passed scripted tests. A live-model run is still unverified. |
| Numbers | - | A single-cell check ran. A 2 × 2 paste is still unverified. |
| Safari, Calendar, Preview, PowerPoint | - | No live task result in this table. |
| PDF.js | ~ | Tried an experimental app guide in headless Chromium. Both PDFs opened at the right page with and without the guide. |

**Known issue in 0.1.34.** In headless tests, the released helper saved an unchanged schedule more than once in 3 of 10 runs and a room booking more than once in 2 of 3. The final data looked correct in every run. These buttons were labeled Save and did not ask for confirmation. We observed these repeats in an automated browser host.

**Retested for 0.1.35.** Hansom now checks the page after a Save, and asks before most repeats of the same Save with nothing changed. We tested this instruction on GPT-6.1 Sol with made-up pages. Two orders were both saved in 10 of 10 runs, and three sheets in 6 of 10 (0.1.34: 10 and 4). On a page that looks the same whether it saved or not, Hansom said in 8 of 8 runs that he could not tell. It is not perfect: on slow pages he still saved twice without asking at least 5 times, and we stopped that test early. Watch him where a second copy would hurt.

The check covers buttons that begin with Save, Update or Create, and the same words in a few other languages. It does not cover Return in a form field. Send, pay, book and delete buttons ask every time.

[Report a workflow you tried](https://github.com/sofianhamiti/hansom/issues/new?template=workflow.yml) with the app, version, task and outcome. A failure or manual step is worth reporting. Use invented data. If you know a useful app control or shortcut, [contribute a short guide](../CONTRIBUTING.md).

<details>
<summary>How we tested</summary>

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

The Notes and Excel results above each describe one run on 0.1.34.

## Try one and tell us

Use a sample document you can share. For example, put a bold heading above two short paragraphs in TextEdit, select the first paragraph, and ask Hansom to replace it with two lines. Check the replacement, the bold heading, the second paragraph, and whether Hansom’s reply matches what happened.

[Report a workflow you tried](https://github.com/sofianhamiti/hansom/issues/new?template=workflow.yml) · [Suggest a job you’d like someone to test](https://github.com/sofianhamiti/hansom/issues/new?template=idea.yml)

One attempt is worth reporting, including a failure or a time you took over. Start with invented content and share only what you choose. A short description is enough.

</details>
