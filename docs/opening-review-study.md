# Opening screen and source context trials

On December 22, 2026 we repeated two [previous Android briefs](action-review-study.md).
The new pre-edit check found a problem behind Notive’s appearance picker.
Using manually selected lines reduced model input by **42.4% in Notive**
and **16.2% in Streak** with the same guidance. The pass counts stayed
the same. Streak took longer with excerpts.

## Full files versus excerpts

Each builder got one attempt. The first pair per app used identical
guidance. Only the source selection varied. The verdict covers the
original interaction and visual checkpoints.

| App | Run | Source | Cases | Verdict | Input tokens | Total tokens | Seconds |
| --- | --- | --- | ---: | --- | ---: | ---: | ---: |
| Notive | M1 | Full | 4/4 | Passed | 29,923 | 32,606 | 65.196 |
| Notive | M2 | Excerpts | 4/4 | Passed | 17,223 | 19,587 | 59.310 |
| Streak | J1 | Excerpts | 3/3 | Failed | 21,692 | 23,044 | 39.085 |
| Streak | J2 | Full | 3/3 | Failed | 25,893 | 27,094 | 36.228 |

## Follow-up with revised guidance

Scrolling fixed Notive’s overflow but still left a word split across
lines. Streak’s first two drafts left four checklist toggles without
accessible names. We updated the guidance to suggest an adaptive
alternative to wrapping, and tell builders where to put labels and
touch constraints. Fresh builders used the same excerpts.

| App | Run | Cases | Verdict | Input tokens | Total tokens | Seconds |
| --- | --- | ---: | --- | ---: | ---: | ---: |
| Notive | M3 | 4/4 | Passed | 17,246 | 19,728 | 60.130 |
| Streak | J3 | 3/3 | Failed | 21,695 | 23,436 | 49.685 |

**Notive.** On the original 411 dp home screen, the sidebar left 110 dp
for the editor text. At 2× the editor title took four lines at 48 dp and
its column overflowed by 11 pixels. An audit of the open sheet missed
both issues. The new opening check identified the geometry and source
locations before the builder started.

We independently reapplied each draft, restarted and audited the home
screen with the sheet closed. All three cleared the overflow. Only M3
cleared both narrow-text findings. It kept the full explanation in a
semantic label on a compact icon and retained visible copy on wider
panes. Its opening screen still had two text-height findings in the
sidebar, three contrast findings, one small target and one unnamed
control. M1 changed more of the sidebar and cleared the height and
target findings. That code was outside the chosen excerpts. These replay
measurements are separate from the verdicts and times above.

**Streak.** The Dart scan predicted 32×36 dp for a row action and located
another small action in the same file. J3 cleared the label finding
and reduced small targets from 26 to 18 on the final screen. Two contrast
findings remained. The original editor started with 14 small targets.
The brief asked to keep unrelated controls unchanged.

## Reproduction and limits

* Use the [pinned apps and Android setup](action-review-study.md#what-the-measurements-cover),
  the [appearance plan](fixtures/appearance-sheet-plan.json) and the
  [checklist plan](fixtures/note-checklist-plan.json). Use one builder,
  zero repairs, no design memory, no layout reviewers and the same
  three Notive files or single Streak file in both arms.
* The [Codex adapter](../tool/feature_team/README.md#choose-source-files)
  received the full Notive theme provider, sidebar lines 1–82 and 736–799,
  and editor lines 1–38 and 130–210 in M2 and M3. J1 and J3 received
  `lib/features/todos/pages/todo_editor_page.dart` lines 1–305,
  642–914 and 1056–1293. M1 and J2 received the complete files.
* [Per-run measurements](fixtures/opening-review-results.csv) include
  command time through verification, builder time, prompt bytes and
  token usage. J2 had 12,672 cached input tokens included once.
  Independent read-only `gpt-6.3-astra` calls used matching source
  hashes per app. All six drafts compiled. Separate analysis of the
  selected files found no errors or warnings. M3 added one informational
  deprecation diagnostic. The source copies were restored after testing.
* The ranges were selected by hand. Selection time is outside the
  measurements. This small repeat study cannot establish an advantage
  on new assignments or isolate the effect of guidance from model
  variation. There was no independent aesthetic score.
