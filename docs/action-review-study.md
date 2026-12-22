# Catching problems before the first edit

On December 22, 2026, ten independent builders took one shot each at
three new feature briefs. All ten passed their scripted interactions.
**Neither group won on a fresh brief.** The original pairs failed the
visual checks on two screens. After we changed FlutterPilot, two new
builders solved the ConverterNOW brief. Two more improved Streak, which
still failed. Both builders passed the remaining new brief in Notive.

A [follow-up on opening screens and source excerpts](opening-review-study.md)
measures the background separately and compares shorter builder prompts.

## Original pairs

| Brief | Builder | Run | Cases | Full verdict | Tokens | Seconds |
| --- | --- | --- | ---: | --- | ---: | ---: |
| [Submitted unit search](fixtures/unit-search-plan.json) | Plain | U1 | 4/4 | Failed | 18,918 | 29.570 |
| ConverterNOW | Original FlutterPilot | U2 | 4/4 | Failed | 20,299 | 32.914 |
| [Note to checklist](fixtures/note-checklist-plan.json) | Original FlutterPilot | N1 | 3/3 | Failed | 27,112 | 38.635 |
| Streak | Plain | N2 | 3/3 | Failed | 25,187 | 29.560 |

ConverterNOW's submitted search used to show a blank page. Both drafts
fixed that. Both inherited the original clear icon's 2.68∶1 contrast
against a 3∶1 minimum. A separate measurement with text in the unedited
search field reproduced the failure at `lib/pages/search_page.dart:67`.
The control was absent from the empty starting screen.

Streak's empty editor already had 14 undersized targets and two contrast
findings. The final screen in both runs contained 26 undersized targets,
one grouped finding for four unnamed checklist toggles and two contrast
findings. Counts across different UI states cannot isolate regressions.

## Reruns after diagnosis

The [preparation step](feature-workflow.md#prepare-the-first-edit) now
supplies measured opening issues and source-based hints for controls
that may appear later. All builders started with the original source.
They received no previous draft or repair attempt. These four runs
reuse the problems that informed the change. Keep them separate from
the fresh pairs.

| Brief | Run | Cases | Full verdict | Tokens | Seconds |
| --- | --- | ---: | --- | ---: | ---: |
| ConverterNOW | U3 | 4/4 | Passed | 20,503 | 34.549 |
| ConverterNOW | U4 | 4/4 | Passed | 20,446 | 32.037 |
| Streak | N3 | 3/3 | Failed | 27,570 | 41.555 |
| Streak | N4 | 3/3 | Failed | 27,561 | 42.085 |

The opening search had no measured blocking issues. The Dart scan flagged
a conditional icon button with inherited color. Both drafts changed its
color and passed the checks. Grid space and color advisories remained.
Both Streak drafts cleared the missing labels. The final screen still
had one contrast finding and 22 or 18 small targets respectively.

## Fresh brief after the change

| Brief | Builder | Run | Cases | Full verdict | Tokens | Seconds |
| --- | --- | --- | ---: | --- | ---: | ---: |
| [Appearance picker](fixtures/appearance-sheet-plan.json) | Revised FlutterPilot | A1 | 4/4 | Passed | 32,271 | 57.622 |
| Notive | Plain | A2 | 4/4 | Passed | 30,335 | 52.895 |

Both switched theme modes, reopened with Dark selected and restored
System. The assisted draft cost 1,936 more tokens and 4.727 more seconds.
Both had reading order and color advisories. At double text size the
dimmed editor behind each sheet broke “selected” across lines. A passing
sheet does not guarantee a polished background. There was no blinded
aesthetic review in this study.

## What the measurements cover

* [Per-run data](fixtures/action-review-results.csv) includes input,
  output, cached input, agent time, wall time and analyzer diagnostics.
  Cached input counts once. Total time covers the implementation request
  through automated verification, excluding emulator setup, separate
  analysis and manual review. Other local workloads varied. One pair per
  brief cannot establish a general improvement in speed or success.
* Each fresh, ephemeral, read-only Codex call used `gpt-6.3-astra`,
  the same brief, byte-matched source context and edit schema within
  a pair. Only the assisted builders saw FlutterPilot's preparation,
  controls, project context and criteria. Both groups used the same
  runner for edits, hot reload and verification. No repair, separate
  layout review or project design memory was used. No analyzer errors
  or warnings appeared in the selected files. Existing informational
  diagnostics remained at the same counts by type.
* Use the [pinned app setups](public-app-trials.md) in disposable Android
  11 debug sessions. Start ConverterNOW at Length → Search with an empty
  field and keyboard open. Start Streak in a new blank to-do with the
  keyboard open. Both used 360 dp widths. Streak autosaves, so earlier
  to-dos remained outside the editor. Start Notive at 411×923 with the
  sidebar expanded, no note selected and the theme set to System.
  The plans check specific interactions and visible markers. They do
  not prove every requirement, such as Streak persistence after restart.
* On the untouched Notive home screen, warm preflight took a median
  **219.5 ms** with the new checks versus **178 ms** before, with
  1,841 versus 1,272 output bytes. Ten alternating pairs followed a
  warm-up pair using the same updated session worker. A normal
  implementation with style learning reuses its opening audit.
