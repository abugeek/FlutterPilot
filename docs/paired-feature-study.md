# Paired Flutter feature study

On December 22, 2026, 12 independent Codex builders implemented three
features in two public Flutter apps. **First-pass success tied at 4/6.**
FlutterPilot finished one more assignment after a single allowed repair.
Its six runs took 53.651 seconds less in total and used 17,318 more tokens.
Two pairs per brief are enough to find failure modes, but too few to
establish a general speed or quality advantage.

| Across six runs per group | Plain Codex | Codex with FlutterPilot |
| --- | ---: | ---: |
| Passed all first-draft gates | 4/6 | 4/6 |
| Passed all first-draft interactions on hot reload | 5/6 | 6/6 |
| Passed by the end of the repair budget | 5/6 | 6/6 |
| Mean blinded first-draft design score | 9.00/10 | 9.58/10 |
| First-draft tokens | 129,120 | 139,895 |
| Total input tokens | 166,118 | 186,063 |
| Cached input included above | 0 | 12,672 |
| Total output tokens | 14,334 | 11,707 |
| Total tokens including repairs | 180,452 | 197,770 |
| Total development time including failed runs | 364.671 s | 311.020 s |
| Median time to verdict | 42.269 s | 36.531 s |
| Time inside Codex CLI calls | 338.840 s | 284.551 s |

[Download the 12 measurements](fixtures/paired-results.csv). Each row
includes the pair, order within the brief, anonymous review code, both
scores, per-draft and cumulative token counts, verdicts, analyzer results
and elapsed milliseconds. Cases, images, visual pass and findings refer to
the first submission. An early stop leaves later cases untested. The
[review records](fixtures/paired-reviews.json) include all dimension
scores and the reasons given by each reviewer.

## What the builders produced

Each row combines two runs per group. Design scores are means. Tokens
and times are totals through the last verdict, including any repair.

| Brief | Group | First → final | Design / 10 | Tokens | Seconds |
| --- | --- | ---: | ---: | ---: | ---: |
| [Category filter](fixtures/converter-filter-plan.json) | Plain | 2 → 2 | 8.50 | 38,277 | 84.537 |
| Category filter | FlutterPilot | 2 → 2 | 9.25 | 41,319 | 73.061 |
| [Folder validation](fixtures/notive-folder-plan.json) | Plain | 0 → 1 | 8.50 | 105,026 | 220.645 |
| Folder validation | FlutterPilot | 0 → 2 | 9.50 | 115,855 | 178.258 |
| [Grid and list views](fixtures/category-views-plan.json) | Plain | 2 → 2 | 10.00 | 37,149 | 59.489 |
| Grid and list views | FlutterPilot | 2 → 2 | 10.00 | 40,596 | 59.701 |

**ConverterNOW filter.** All four handled mixed-case input, an empty
result and clear. Plain builders used `onChanged`. Both assisted builders
used `ValueListenableBuilder`. At 2× text with the keyboard open, reviewers
preferred B4 because it kept two full tiles visible. Other layouts exposed
only one complete tile or part of the next icon. B4 also triggered spacing
and color advisories. The reviewers and the automated checks measure
different aspects of quality.

**Notive folder dialog.** Every draft showed a visible name caption.
FlutterPilot flagged the actual field as unlabeled after whitespace input
in all four. Three repairs cleared the gate. Plain run T6 fixed the disabled
Create button but still failed that gate. This screen accounted for 42.387
seconds of the 53.651-second time difference. A high screenshot score
alone missed the problem. We did not run a separate TalkBack assessment.

**Restart check.** T6 added a listener when initializing its controller.
Hot reload kept the existing dialog state, and typing a valid name left
Create disabled. In a separate check, we reapplied each original submission,
hot-restarted the app and opened the dialog again. All four then passed
all three interaction cases. The field-label finding persisted in all four.
This removes the interaction difference in the replay and leaves the
original overall first-pass tie unchanged. No agent saw the replay.

**ConverterNOW view switch.** We added this brief during the study to
include a feature outside the existing fixtures. All four used `SliverList`
and `ListTile`. All passed switching to the list, restoring the original
grid and reopening the list at large text. Both reviewers gave all four
10/10. This brief offered little separation. Its restored-grid count of
eight came from the warm fixture and may differ
on other screen sizes.

## How to interpret the comparison

- **Scope.** We compared assistance during implementation. Both groups
  used the same FlutterPilot runner to apply literal edits and evaluate
  them. Plain agents had no FlutterPilot instructions, context, tools or
  detailed findings. On repair they got the updated sources and a short
  test summary with completion counts, failed case names and visual status.
  Assisted agents got the standard [builder adapter](../tool/feature_team/codex_adapter.py)
  with selected sources, FlutterPilot project context, structured criteria,
  controls, guidance and detailed failure evidence on repair. The extra
  information is part of the treatment. Neither group could independently
  drive the app, search the repository or run tests. This measures that
  specific workflow. The broader [27-assignment benchmark](../tool/feature_bench/README.md)
  covers a different question.
- **Isolation.** Codex CLI 0.179.0 used `gpt-6.3-astra` in fresh read-only
  ephemeral sessions with user config ignored, subagents disabled and
  the same edit schema. Each call used its own directory. We verified equal
  first-draft source hashes within each brief, matching brief text and no
  builder tool events. Sources were the initial page and `utils_widgets.dart`
  for ConverterNOW, and the create-folder dialog and `word_style_editor.dart`
  for Notive. Each brief ran twice per group, reversing order for the
  second pair. Different apps could run concurrently. Each run started
  from restored source files. The apps used synthetic data and were
  instrumented as in the [Android trials](android-field-trials.md).
- **Environment.** FlutterPilot `15ae580`, Flutter 3.50.0, Dart 3.14.0,
  Windows, warm Android 11 debug builds and read-only emulators.
  ConverterNOW `0b5da2b` ran at 360×752 logical pixels and Notive
  `8423e8d` at 411×923. The API 37 emulator crashed during preparation
  before any Notive builder ran. Both groups used API 30 for every scored
  run. The filter and folder briefs have informed past FlutterPilot
  development, so results may favor familiar tasks.
- **Success.** The shared runner used `fp feature run` with `--implement`,
  `--apply`, `--team`, `--agent-stats`, `--no-design-memory`,
  `--repeat-cases` and `--repairs 1`. First pass required an applied,
  running draft, three passing behavioral cases and all required visual
  gates, including 2× text at the last checkpoint. Advisories did not
  fail a run. Only a failed first draft could receive one repair, in a new
  session. We analyzed the two selected Dart files in separate copies
  for every submission. No errors or warnings appeared. Notive already
  had informational lints. These checks do not certify all navigation,
  persistence, localization or release performance.
- **Design.** Two fresh sessions of the same model per brief saw only
  coded first-draft screenshots, the brief, viewport and keyboard inset,
  in opposite candidate orders. Each gave 0–2 points for hierarchy,
  spacing, legibility, state clarity and fit. A visible usability problem
  earned 0, a usable design with a visible weakness 1 and no visible
  problem 2. We averaged the two totals per draft, then averaged drafts
  equally. Each reviewer saw four states per ConverterNOW draft and the
  shared whitespace state per Notive draft because T6 stopped early.
  These are subjective AI ratings with a ceiling effect.
- **Cost.** We summed Codex `turn.completed` input and output counts for
  eight calls per group, including two repairs each. Reported cached input
  was 12,672 in G4 and zero elsewhere. The six independent review calls
  used another 112,704 tokens combined, outside development costs.
  A monotonic timer around each
  feature command included context preparation, submission, edit handling,
  hot reload, verification and any repair or rollback. Times are summed
  per assignment, excluding app setup, between-run resets, independent
  analysis, screenshot grading and restart replays. Most of the measured
  difference arose during model calls. It does not establish faster device
  actions.

## Follow-up on persistent field labels

We ran four more independent Notive builders on December 22. Two used
FlutterPilot `15ae580`. Two used the same workflow with
[guidance for text fields](feature-workflow.md) added before the first
edit. The same model, app sources, brief, checks and Android 11 viewport
applied to both groups. We reversed the order in pair two and disabled
repairs. These runs are separate from the original comparison.

| Pair | Draft | Builder | First pass | Input | Output | Time |
| --- | --- | --- | --- | ---: | ---: | ---: |
| 1 | R1 | Previous | Unlabeled field | 25,855 | 3,153 | 73.530 s |
| 1 | R2 | Updated | Passed | 25,922 | 3,294 | 74.420 s |
| 2 | R3 | Updated | Passed | 25,922 | 3,599 | 87.258 s |
| 2 | R4 | Previous | Unlabeled field | 25,855 | 3,236 | 75.060 s |

All four passed all three interaction cases. Only the two updated drafts
passed every visual checkpoint, including the whitespace state and 2×
text. Both attached the existing caption to `InputDecoration.labelText`.
The extra input was 67 tokens per run. Including generated output, the
updated pair used 58,737 tokens versus 58,099 previously. Average time
to first verdict rose from 74.295 to 80.839 seconds.

A separate updated ConverterNOW filter draft (R5) also passed all three
cases and four visual checkpoints. It used a localized search label, took
48.135 seconds and consumed 19,364 input and 1,837 output tokens. The
filter already passed in the original study.

This result supports the change on the known dialog. The original 4/6
first-pass result still stands. For a broader estimate, test unfamiliar
forms under the same conditions and keep previously seen tasks separate.
Count any repair as another attempt. For layout-only tasks, try a
smaller initial context and expand it on failure.

## Preparation and independent review on Android

We repeated two existing briefs with the [first-edit preparation](feature-workflow.md#prepare-the-first-edit)
enabled. Each builder and reviewer used a fresh ephemeral Codex session.
The Notive runs used the same sources, model, brief, device and checks.
One added a layout proposal and independent critique. The other used
the default single builder. No implementation repairs were allowed.

| Run | Task | Calls | First pass | Input | Output | Total | Seconds |
| --- | --- | ---: | --- | ---: | ---: | ---: | ---: |
| G1 | Notive with layout review | 3 | Passed | 54,959 | 4,227 | 59,186 | 107.894 |
| G2 | Notive default | 1 | Passed | 25,363 | 3,493 | 28,856 | 77.436 |
| G3 | ConverterNOW filter default | 1 | Passed | 18,986 | 1,908 | 20,894 | 62.724 |

**Notive.** Preparation located a title in a row without a width bound
and a hint without a persistent field label. It supplied the 411 dp
viewport width, the keyboard top at 641 dp, 8 dp gaps and a 14 sp
medium-weight label convention. The layout proposal reused those
values. The critique approved the first proposal. Both implementations
passed the three interaction cases and the four visual checkpoints.
Spacing, radius or color advisories remained.

The two extra calls used 29,618 tokens and 21.823 seconds inside the
adapters. The reviewed implementation also differed from the default
one. With just one run per condition, the difference in total time
cannot be attributed entirely to the review. The default builder used
559 fewer input tokens than R2 and R3. The ConverterNOW builder used
378 fewer than R5. Neither comparison measures billing or a general
improvement in first-pass success.

**Learning check.** We separately replayed the two saved P2 proposals
on the original Notive sources with repair memory enabled. The first
failed the field label check and the second passed. The local counter
file contained only `{"current/unlabeled/fieldLabel":[1,0]}`. Both
text-entry briefs retrieved the association. The grid/list switch
did not. The replay involved no model call and is excluded from the
table. The app sources were restored after every run.
