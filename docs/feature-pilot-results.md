# Feature workflow field notes

See the [paired Android study](paired-feature-study.md) for 12 independent
implementations with and without FlutterPilot builder assistance.
The [Android action study](action-review-study.md) covers ten more
first drafts, including reruns after adding pre-edit accessibility checks.

On December 22, 2026 we ran one live Codex pilot with
[ConverterNOW 4.7.1](https://github.com/ferraridamiano/ConverterNOW/tree/0b5da2bea1756beab13eb5c852307cac3f8b15ab)
on Windows in debug mode. **The original handoff did not complete.**
The [27-assignment study](../tool/feature_bench/README.md) is a separate
balanced comparison. There is no comparative speedup, first-pass rate or
blind design score from one pilot.

## What happened

The task was to implement responsive conversion history with save, restore,
deletion, persistence and regression coverage. The operator prepared a fresh
Git archive with generated assets, bundled exchange rates, FlutterPilot
instrumentation and separate Windows preferences. It ran `fp feature context`
and supplied the project summary and relevant public Dart files to the Codex
CLI (0.179.0, default model, read-only). The operator requested a single
structured proposal with edits, tests and a plan. It drove FlutterPilot on
the agent's behalf. There were no follow-up model calls or corrections.

| Measure | Result |
| --- | ---: |
| Reported input tokens | 30,846 |
| Reported output tokens, including reasoning | 7,665 |
| Total | 38,511 |
| Model call | 160.2 s |
| End to end, including dependency setup, inspection, launch and teardown | 240.0 s |
| Proposed changes | 16 edits across 4 app files, plus one test file |
| Feature preflight | 372 ms |
| Edits applied to lib by the pilot | 0 |

The plan required `history.save` and `history.open` to be visible before
implementation. Those buttons were part of the proposed feature. Preflight
correctly stopped the operation. The harness recorded a submission with
unchanged app sources and an added test. The submission did not satisfy
the task. The CLI default model alias and unblinded operator make this an
exploratory pilot. It is excluded from the paired study.

## Separate diagnostic reproduction

We applied the exact proposal to another local copy. Its analyzer reported
three informational deprecations and no errors. Two tests passed. Both
widget tests timed out waiting for the dialog to settle. On the running app,
saving a conversion raised a missing MaterialLocalizations error. A viewport
audit alone reported no layout violations even though the dialog was broken.

| Finding | Change and evidence |
| --- | --- |
| References were confused with future controls | `fp feature context` describes the distinction. `fp feature preflight` lists unavailable references together before a builder runs. |
| The dialog used a different Material library from the app | Project context now lists observed UI imports and warns about this combination. Using the app's material_ui import in the diagnostic dialog and tests fixed localization. |
| An async write queue retained a completed future across test environments | The diagnostic copy releases the completed tail when no newer write is pending. The four generated tests passed, including 2× text with a simulated keyboard at widths of 390 and 1180. FlutterPilot now passes recognized failure categories and source positions to the builder for local checks. |
| A history row was a keyed Text, while key plus text required an editable field | The SDK now checks a directly keyed plain Text. A matching value elsewhere, an ancestor wrapping the label, or an obscured field cannot satisfy that assertion. Direct and chained checks share this behavior. |

With those corrections already in place, the **original three case sequences**
passed in 4.143 seconds. They saved two conversions, checked the newest result
at index zero, restored the older value, deleted one entry and checked the
remaining result after reopening history. The final screen rendered at
390×810 and 1180×800, then returned to its original size with zero uncaught
errors. The previews showed a single 1500 m → 1.5 km row. Spacing, corner
radius and color hints remained for human review. These are local checks
on a repaired implementation. They do not establish model quality.

## Persistence needed its own test

Closing and reopening the dialog passed. **Stopping the Windows app and
starting it again failed.** The saved row was on disk. The proposed reader
required a runtime List<String> and discarded the list returned after a
restart. In the separate diagnostic copy we accepted a list and validated its
entries as strings before decoding them. No new model requests were made.

Two independent runs then passed on consecutive process launches. Times cover
the feature checks after startup. Both runs also audited the final screen at
the two widths.

| Checks | Result | Time |
| --- | ---: | ---: |
| Recover the previous length, save 25 °C → 77 °F above it, restore length from the temperature page | 3/3 | 3.528 s |
| Recover both entries on another launch, restore temperature, remove it and retain the original length | 3/3 | 3.201 s |

The four generated tests passed again after the storage correction. A future
benchmark should require a fresh process for persistence criteria even when
the app's own tests and an in-session reopening both pass.

## Automated restart checks

A later local run used the same repaired diagnostic app and a guarded process
restart. No external agent was called. The server checked the device, project,
entry point, service identity and writer before stopping the app, then required
a different process ID and a new writer before opening History. The command
times below include a warm rebuild, reconnection and the two checks. They
exclude the initial launch. Each is a single observation in a debug build.

| Target | Before exit | After relaunch | Total |
| --- | --- | --- | ---: |
| Windows desktop | 2370 m → 2.37 km | Same newest entry passed | 11.157 s |
| Windows with the list-type bug restored temporarily | 4280 m → 4.28 km | Missing entry correctly failed | 17.088 s |
| Android 11 x86_64 emulator, 2 GB, 360×752 logical pixels | 7830 m → 7.83 km | Same newest entry passed | 30.342 s |

For the same [criteria file](fixtures/history-criteria.json), the compiled
Windows CLI took 42.8 ms median and 47.4 ms p95 over 30 separate process
invocations after one warmup. Each `fp feature plan criteria.json --json`
produced the same plan used by Android. Minifying both JSON documents
gave 504 versus 1045 UTF-8 bytes and 126 versus 256 tokens using tiktoken
0.14.0 with the o200k_base encoding. This measures one example's input
description and expansion only. To keep the expanded plan outside the
model context, use `--out` and review the saved file before execution.

The [Android criteria](fixtures/history-criteria.json) compiled into a plan
with an exact keyed check on both sides. We used a read-only emulator instance
and a distinct application ID. The new process opened with blank conversion
fields. History retained the expected row. Both audits reported four spacing
and eight color observations as suggestions, with no blocking findings.
A first attempt to run the Windows control while a previous dialog was open
failed before saving. We closed the dialog, ran the control and restored the
original source bytes. The control did not automatically replay its write.

On Windows, 22 consecutive VM queries split evenly between two start times
one millisecond apart for a single process. Using the VM service isolate ID
when present allowed 14 consecutive preflight checks to agree. A competing
client was denied the writer. See [session ownership](session-workflows.md)
when upgrading a running session.

## Responsive design checks on the diagnostic build

On December 22 we tested the [length layout plan](fixtures/length-composition.json)
on the same instrumented Windows app. Start on Length in English at default
text scale with the original unit order. The plan checks 1500 m → 1.5 km,
then runs six geometry checks across three real window sizes. The fields
stack at 390×810 and 520×810. At 1180×800 the grid places them in different
columns, so leading-edge alignment applies only at the smaller sizes.
The 500 dp width cap is a test constraint for this run.

A local scripted builder inserted 20 dp before the kilometers field only
below 450 dp. The first run isolated the violation at 390×810 and reported
`lib/utils/utils_widgets.dart:106:20`. The adapter required the correct
width, source, target and 20 dp versus 0 dp evidence before undoing its
edit. Verification passed on the second attempt. Both passes took 7.548 s
together, with three previews per pass. The original file digest and window
size matched afterwards. This tests evidence delivery and replay. It does
not measure a model's ability to choose a fix.

In the Android 11 emulator (2 GB AVD, 360×752 logical pixels), saving
7830 m showed 7.83 km in the history dialog. The result text measured
16 dp at weight 500, the input 16 dp at 400, the gap between the two boxes
including the arrow 38 dp and the restore row 268 dp wide. Reversing the
hierarchy and requiring a 36 dp gap produced two violations. Checking the
meters field on the covered page exposed a visibility bug. After the fix,
that request reported incomplete coverage and the visible row passed again.

| Warm Android audit | Median | p95 | Median compact shell response |
| --- | ---: | ---: | ---: |
| Design review | 59 ms | 65 ms | 1,893 bytes |
| Same review plus three composition rules | 61 ms | 70 ms | 2,590 bytes |

These are observed session timings in a debug build without previews.
We alternated the order, discarded two warm-up pairs and kept 30 pairs.
The nearest-rank p95 is sample 29 of 30. Response bytes are UTF-8 after
compact JSON serialization in PowerShell. They are not model token counts.
Neither the emulator nor this short run establishes release performance.

## Learning the grid from a running screen

The [learning plan](fixtures/length-learn.json) uses the diagnostic Windows
build on Length. It contains no style values, control pairs or manual
geometry rules. In a separate scripted trial the builder changed every
conversion row's horizontal padding from 15 dp to 20 dp. A 4 dp grid check
alone favors the new value. The conversion assertion still passed.

The pre-edit sample established six patterns across two viewports. It saw
`[15,8,15,8]` on seven rows at 390×810 and sixteen at 1180×800. The first
verification reported `[20,8,20,8]` at `lib/utils/utils_widgets.dart:99:12`
in both layouts. The scripted adapter required the expected and measured
values and source before restoring the original inset. The second attempt
matched all six patterns and restored the original source digest. The run
took 5.087 seconds including both passes. No model was asked to invent or
select the repair.

### Windows resize timings

We ran `audit_screen_health` with `conventions` and `preview` enabled at
390×810 and 1180×800 on the same running debug app. Each batch discarded
one warm-up, then kept ten consecutive calls. Each call captured two PNGs
and verified restoration to 1264×681. These are sequential local batches.

| Windows resize path | Median session time | Median including CLI |
| --- | ---: | ---: |
| PowerShell on each resize | 2,218.5 ms | 2,240 ms |
| Native resize and earlier polling | 1,061.5 ms | 1,081 ms |

To repeat the audit, open Length in a warm debug session. Call
`get_app_summary` to confirm the app, then pass these arguments to
`audit_screen_health` through the same session each time.

```json
{"viewports":["390x810","1180x800"],"preview":true,"conventions":true}
```

The session timings in collection order were as follows, in milliseconds.

| Path | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| PowerShell | 2228 | 2189 | 2269 | 2668 | 2206 | 2220 | 2217 | 2201 | 2222 | 2177 |
| Native | 1076 | 1049 | 1070 | 1094 | 1089 | 1053 | 1070 | 1052 | 1046 | 1050 |

The median for this operation improved by **2.09×**. All ten pairs produced
equal style profiles. Nine pairs had identical finding counts. One earlier
PowerShell run reported a 1 px clip on the floating Clear button. We moved
layout sampling after the existing animation wait. No repeat showed that
clip. Up to 14 RGB pixels differed between corresponding previews. Neither
pixel identity nor equivalent behavior on other platforms is established.

The Windows server tries the visible resizable window of the target process
and checks the viewport reported by Flutter. The prior path remains available
for minimized, maximized and unsupported windows. The implementation accounts
for [DPI virtualization](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getwindowrect)
and uses [asynchronous window positioning](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setwindowpos).

### Checks on other layouts

One Streak warning was an intentional heavier selected tab. After separating
selected and disabled states the extra warning disappeared. At 390×810 and
1100×800 the bounded sample yielded five and two consistent patterns in
Streak, and one and three in Notive. The narrow Notive pattern was a fill
color only. An enforced run cannot use that alone as a layout reference.
The earlier accessibility and overflow findings remained visible.

## Three first drafts of a filter dialog

We tested the [filter plan](fixtures/history-filters.json) in the diagnostic
ConverterNOW copy. The new dialog is a benchmark fixture outside the upstream
app. The host opens it from History with synthetic source and destination
filters. Reset clears both controllers and closes the dialog only if both
are empty. The trial does not implement a search engine or evaluate relevance.

Three independent agents each submitted one Dart file without seeing the
other candidates or running tests. The common brief asked for a responsive
Material 3 no-match dialog, two editable unit filters, an explanation and a
touch-friendly reset action. It supplied exact keys and the two viewports.
The first agent received that brief alone. The second received the three
patterns too. We gave a third agent the same task with additional guidance
about compact button density after observing the first two failures.

| Input | 390×810 fields | 1180×800 fields | Reset height | Checks passed |
| --- | --- | --- | ---: | ---: |
| Brief | Stacked, 302 dp | Stacked, 384 dp | 40 dp | 4 of 6 |
| Brief and initial patterns | Stacked, 302 dp | Side by side, 248 dp | 44 dp | 4 of 6 |
| Patterns with density guidance | Stacked, 302 dp | Side by side, 240 dp | 48 dp | 6 of 6 |

Each width contributes three measurements. All drafts supported editing
both fields and resetting on Windows. We also ran the third through
`fp feature run` in 1.378 s including both previews and restoration. This
excludes generation, host integration and app launch. One task per condition,
with the third prompt informed by previous failures, cannot establish a
first-pass success rate, causal advantage or aesthetic preference.

### What changed during the trial

* The first two submissions both hit a host integration issue. The task used
  Flutter Material while ConverterNOW uses the material_ui package. We supplied
  Flutter's Material localization delegate and a Material 3 theme using the
  host brightness and primary color for all three in the same test harness.
  We measured the unchanged submissions in that corrected host.
* The code specified minimum heights of 48 and 52 dp in the first two
  submissions. [Flutter applies visual density after minimumSize](https://api.flutter.dev/flutter/material/ButtonStyle/minimumSize.html).
  Standard density on each button alone restored the intended heights.
  All six measurements passed for both repaired versions.
* The checker initially treated the trailing space at a soft wrap as visible
  text and reported a 2.04 dp alignment error on centered copy. Measuring
  non-space runs fixed it. A stricter intermediate check also confused
  font extents with clipped content on Windows. We rechecked all three
  drafts and the two density repairs after correcting the measurement.
* ConverterNOW's own fields come from another Material library. The SDK now
  checks for a real editor beneath an unfamiliar TextField implementation.
  The native Length grid measured a 36 dp vertical gap at phone width.
  It falls outside the preset for a tightly grouped pair. We left the grid
  unchanged. The preset is opt-in.

### Android with a real keyboard

We ran the third submission on a read-only Android 11 emulator with 2 GB
RAM at 360×752 logical pixels. The disposable debug project excluded
release signing configuration that required absent credentials. The
original source and Gradle files were restored after testing.

The three checks passed before typing. After entering Feet in the second
field, the keyboard occupied 249 dp. The dialog's own scroll viewport ended
at y=479, above the keyboard at y=503. Only 19 of the button's 48 dp remained
visible. The center failed the hit test. Sampling pixels outside the clip
also produced two spurious contrast warnings. Restricting contrast samples
to visible bounds removed them. The SDK now distinguishes the layout clip
from a direct keyboard overlap and reports the full and visible sizes.

In a separate repair we hid the decorative illustration and its top spacer
while the keyboard was open. All three checks passed with the keyboard up
and down, `assert_widget(visibility: "actionable")` passed, and tapping reset
returned to Length. We repeated the comparison with native screenshots.
A hot restart sometimes preserved the keyboard, so each trial checked its
actual state before and after typing.

| Android audit | Median session | p95 | Median compact response |
| --- | ---: | ---: | ---: |
| Design review | 66 ms | 71 ms | 1,017 bytes |
| With three patterns | 63.5 ms | 72 ms | 2,082 bytes |

We alternated the order on the repaired screen, discarded two warm-up
pairs and retained twenty pairs without previews or the keyboard. p95 is
the 19th sorted observation. Bytes include the shell harness timing field
in compact UTF-8 JSON. The sample shows similar latencies and a larger
response. It does not demonstrate a speedup or measure model tokens.

### Reference choices

The checks deliberately separate an explanation from an action. For
example, the iOS [Instagram saved effects screen](https://mobbin.com/screens/80306b92-d892-42b0-a4cc-502716366b58?utm_source=chatgpt&utm_medium=ai-assistant&utm_source_platform=mcp)
explains the empty state, while the iOS [ASOS saved items screen](https://mobbin.com/screens/039e0aa5-b68a-4ac9-8596-1c93cfdc7940?utm_source=chatgpt&utm_medium=ai-assistant&utm_source_platform=mcp)
also offers an action. The iOS [Meetup signup form](https://mobbin.com/screens/6760209a-dfe6-41e6-8d18-7fcff04f8c37?utm_source=chatgpt&utm_medium=ai-assistant&utm_source_platform=mcp)
illustrates grouping inputs with an aligned primary button. These are
structural references only. The width and gap ranges are FlutterPilot
choices. Flutter recommends [constraining wide layouts](https://docs.flutter.dev/ui/adaptive-responsive/best-practices)
and documents [separate Android and iOS target guidelines](https://docs.flutter.dev/ui/accessibility/accessibility-testing).
The touch preset uses the Android-sized target across requested viewports.

## Other live checks

* In a separate test with **scripted** local adapters on ConverterNOW, the
  builder introduced a 20 dp width mismatch. The visual check reported 430
  versus 450 dp at `lib/utils/utils_widgets.dart:106:20`. A repair returned
  the controls to equal widths. Both passes took 2.584 seconds together.
  With zero repairs allowed, the failed run restored the original source
  digest and reloaded in 1.686 seconds. These are single observations.
* On [Streak](https://github.com/InlitX/streak/tree/77ce29413bf8b9d0d65eb83ffd08acb8d642fa01)
  the Today check passed. The two-width audit flagged small tap targets
  including a 120×6 gesture area, and a missing accessible name.
* On [Notive](https://github.com/crindalwalt/project_notive/tree/8423e8d7c877bbca374ff9f0a36dc65b3859f95f)
  the document title check passed. The audit reported two overflow observations,
  including a header extending 79 px to the right, and five missing names.

We repeated both checks with the new heading and gap suggestions enabled on
Windows at 390×810 and 1100×800. Notive starts in the sidebar, so the
initial title assertion failed until we opened the saved Apollo draft.
Both behavioral checks then passed. All finding counts matched the previous
reports, including the 79 px Notive overflow. Neither screen triggered the
two new suggestions. These samples cover only those two screens.

The last two checks used instrumented lab builds. Counts can include the same
issue at more than one width. Streak and Notive ran on Windows. Profile
performance on a physical device and the other model assignments remain
unmeasured here. See the [workflow guide](feature-workflow.md) and
[earlier public app checks](public-app-trials.md) for setup and limitations.

## Keyboard and text scale repair trials

On December 22 we retested the third filter dialog in the instrumented
ConverterNOW debug build. We added the dialog to the test host for this trial. A local scripted adapter validated the preview files, required a
measured primary action failure, and proposed a predetermined Dart edit.
FlutterPilot applied the edit, hot reloaded, repeated the assertion, and
checked all three composition rules again. These timings exclude app launch,
opening the dialog, typing, model inference and source preparation.

| 360×752 logical pixels | Clear filters before | After | Run including one repair |
| --- | --- | --- | ---: |
| Windows, 2× text | 272×24 dp visible, center blocked | 272×48 dp reachable | 2.191 s |
| Android 11, 249 dp system inset | 272×19 dp visible, center blocked | 272×48 dp reachable | 2.143 s |
| Same Android keyboard plus 2× text | Fully clipped at y=656, keyboard starts at 503 | 296×48 dp reachable | 2.307 s |

The Windows run also checked the original layout and a separate simulated
251 dp inset. Both passed before the first edit. The Android run used the
system keyboard on a read-only 2 GB emulator. Hiding optional decoration
repaired each separate failure. The combined case started from that repair.
It needed less padding, shorter copy and removal of the redundant heading.
We verified the typed value after reloading and tapped Clear filters after
the temporary text scale was restored. The combined case initially produced
incomplete evidence, which led to the fully clipped button diagnostic.

A final Windows review at 390×810 and 1180×800 checked two scales, captured
four previews and passed all twelve measurements in 2.492 s. The original
1264×681 viewport was restored. We restored the app and signing configuration
after testing.

### Cost of a repeated review

With the repaired dialog already open on Windows at 360×752, we ran one
unmeasured warm-up per configuration, then five interleaved runs of each.
Medians come from the CLI elapsed timer and a separate wall clock. Each run
used one field or dialog assertion, three rules per layout and no team.

| Conditions | Workflow | Including CLI startup | JSON stdout | PNGs stored separately |
| --- | ---: | ---: | ---: | ---: |
| Current only | 186 ms | 210 ms | 358 B | 0 |
| Current, 2× and simulated inset | 559 ms | 583 ms | 965 B | 0 |
| Same three with previews | 583 ms | 606 ms | 1,224 B | 35,735 B |

The byte counts measure transport size. Model token usage depends on the
client, tokenizer and which images the agent receives. This checks tool
behavior and overhead. It does not measure model design quality or the
likelihood of a first-pass repair. See the [state review guide](feature-workflow.md#check-the-keyboard-and-large-text).

## Two independent summary features

On December 22, 2026 two independent coding agents each submitted one
feature to an instrumented Windows debug build. One added a live To-do
summary to Streak and one added a notes summary to Notive. The brief gave
the agents the keys, the layout criteria and both viewport sizes. They
could read the app and use static analysis. A separate host exercised
their first submissions without providing repair feedback.

| First submission | Stored counts before and after a UI change | Layout contracts | Overall run |
| --- | --- | --- | --- |
| Streak 2.13.0 | Total/open/completed 2/0/2 → 2/1/1 after reopening a task | 12/12 | Passed |
| Notive 1.0.0 | Total/pinned/unpinned 1/0/1 → 1/1/0 after pinning a note | 12/12 | Failed on a host overflow |

We used isolated copies of the [public app trials](public-app-trials.md)
and synthetic test data. We opened each summary from the host, verified
the three exact text values against Hive or SQLite, checked that Done
returned to the original actionable control, changed a record through the
UI and reopened the dialog. We verified the updated values again.
The initial layout checks covered heading hierarchy, the label/value
group and primary action at 390×810 and 1180×800, each at the original
scale and 2×. The [example plan](fixtures/summary-rows.json) assumes the
Streak test dialog is already open with two completed tasks.

### What the host exposed

* Streak mounted a second window. Initially the review rejected the
  multi-view app, and a separate audit counted an unrelated 120×6 dp
  gesture target from the companion window. Scoping the audit and its
  previews to the primary view let the unchanged submission run.
* In Notive the original role grouping treated a 22 sp dialog title as
  a fourth 16 sp body label. Recognizing the title above its wrappers
  removed that advisory. The 331 px bottom overflow at 390×810 and 2×
  text remained. We reproduced it with the dialog closed at
  `lib/widgets/common/word_style_editor.dart:162:16`. The compact failure
  now includes the source, viewport and condition. We left the host
  editor unchanged.

### Controlled defects and cost

After recording first submissions, we temporarily changed one property
at a time in the Notive dialog. The explicit rule caught all five changes.
We repeated them without the six cell keys and the automatic design audit
flagged the same five as advisory. The unmodified group produced no row
advisory. We restored the original submission after each series.

| Change | Observation |
| --- | --- |
| First value tint | #FFB6DA9C against #FFA0CAFD in the second row |
| Second label weight | 800 against 400 at 16 dp |
| Centered second label | 123.19 dp spread in column starts |
| Extra space after the first row | 35 dp gap against 25 dp |
| Long label with a one-line ellipsis | Second label clipped |

With each dialog open, we interleaved plain, design and explicit-rule
audits. After one warm-up per mode, seven measurements per mode used
the session timer and omitted previews. The median design audit before
and after automatic row discovery was 16 and 16 ms on Streak, 15 and
14 ms on Notive. The explicit audit took 19 and 16 ms respectively
afterwards. These small differences do not establish a speedup.

This is a two-feature diagnostic exercise. It does not estimate general
first-pass success, aesthetic preference or the relative effectiveness
of different agents. The [balanced study](../tool/feature_bench/README.md)
requires separate assignments and independent reviews.

## Paired screen repairs and tab-switch reliability

On December 22, 2026 we tested fresh diagnostic copies of the
[three public apps](public-app-trials.md) in Windows debug mode. The
targeted issues were present in the apps before the trial. We took
36 previews across the original screens and the six submissions at
390×810 and 1180×800, each at 1× and 2× text. The narrow viewport
simulates a phone layout on Windows.

Six independent coding agents made one submission each. Both agents
for each app received identical target files, the same brief, three
minutes and access to static tools. One also saw selected FlutterPilot
measurements and source locations from the initial sweep. The host ran
each submission after a hot restart. The agents saw no runtime feedback
during editing. Both ConverterNOW agents lacked generated localization
files in their static copies. The instrumented host had them and both
submissions ran.

| Brief | Original screen | Source only | Source and report |
| --- | --- | --- | --- |
| Preserve complete ConverterNOW captions and 1× density | At 2×, five visible tiles per width needed 84.14 dp of line height in 47.2 or 62.63 dp. The earlier desktop audit reported PASS. | One column on the narrow screen at 2×, with complete captions | Two columns at 2×. Temperature wrapped its last letter alone. |
| Enlarge Streak's five bottom labels | At 2× all five painted at 10.5 dp against 21 dp requested | Variable-width slots cleared the warning | Measured slots with wrapping cleared the warning |
| Reflow Notive's empty editor while retaining access to notes | The 89 dp column wrapped the explanation onto 14 lines and overflowed by 331 px at 2× | Notes and New Note buttons above the editor cleared the overflow | App bar, drawer and New Note action cleared the overflow |

Both grid submissions preserved the normal column counts. The host
scrolled to the last tile, returned to the first and opened Length.
Both Streak submissions switched tabs and returned. Dragging and
folding were outside the runtime checks. In both Notive submissions the
host checked that New Note was enabled, opened the drawer and selected
Apollo draft. **Both populated editors still overflowed by 26.6 px.**
The desktop sidebar also had height warnings. Some contrast and spacing
findings remained in the host apps.

The report provided no clear first-attempt advantage on these tasks.
We added the isolated-letter advisory after inspecting the submissions,
so it is exploratory. This trial cannot establish general agent success
rates or aesthetic preferences. It measures the effect of a frozen
excerpt. The [balanced study](../tool/feature_bench/README.md) has a
separate protocol for interactive agent use and model token accounting.

### What changed in the runtime

Streak switches pages inside a fade with an initially transparent
interval. The new page was in the widget diff before a visible assertion
could find it. On the same report-assisted build we alternated between
To-Do and Today and immediately asserted a count of one for TodosPage or
HomePage. We allowed 24 frames between repetitions, with no delay between
the tap response and assertion.

| Streak check at 390×810 and 2× | Before | After |
| --- | --- | --- |
| Immediate page assertions | 0/8 | 8/8 |
| Median tap service time | 60.5 ms | 208 ms |
| Successful four-step chains in the original app | 0/5 | 12/12 |

The tap now waits for the incoming pane to become visible. The extra
time avoids a premature answer. A repeat on both submissions passed all
16 immediate assertions. The original app also completed six round trips
between phone and desktop with scale changes and no uncaught errors
after the MediaQuery rebuild fix.

For the chain, tap To-Do, assert New to-do, tap Today, assert Week.
Changing only the last post-action snapshot still left the intermediate
assertion too early. The SDK now checks pending transitions between
steps. With a deliberately absent second target, the chain still halted
before tapping Today.

We then alternated the same successful flow as four calls or a single
chain through a persistent CLI session. We dropped the first sample of
each mode and took the median of nine. Wall time includes CLI startup.
Bytes count JSON on stdout. They vary with repeated-control summaries.

| Mode | Sum of service times | Wall time | Reply bytes |
| --- | ---: | ---: | ---: |
| Four calls | 402 ms | 476 ms | 1,809 |
| One chain | 390 ms | 409 ms | 1,101 |

### Cost of the design review

On the original desktop screens we alternated ordinary and design audits,
without previews, dropping one warm-up and taking the median of seven
per mode. Timings are the session's service timer in milliseconds. The
baseline was `760245c`. The order was sequential and concurrent test
load varied, so small timing differences are inconclusive.

| App | Ordinary before / after | Design before / after |
| --- | ---: | ---: |
| ConverterNOW | 14 / 14 | 15 / 16 |
| Streak | 19 / 16 | 26 / 26 |
| Notive | 16 / 13 | 18 / 19 |

The new [screen review](feature-workflow.md#review-a-screen-without-widget-keys)
keeps a measured example per category in compact replies. At 2× with
both viewports and previews, the original ConverterNOW CLI reply grew
from 1,170 to 1,766 bytes, Streak from 1,309 to 1,547 and Notive from
1,306 to 1,751. These sizes exclude separately stored artifacts.

## Checkpoints across a feature

The [ConverterNOW plan](fixtures/category-checkpoints.json) opens the
category grid, opens Length, enters 1500 meters and verifies exactly 1.5
kilometers. Every version passed those assertions. Reviewing only the
final screen missed a defect on the way there.

We ran the [checkpoint workflow](feature-workflow.md#review-each-screen-in-a-flow)
on December 22, 2026 against disposable copies of the
[pinned public apps](public-app-trials.md). These were Windows debug
builds resized to 390 × 810 and 1180 × 800 at 1× and 2× text. They used
test data and hand-written cases. Each attempt executed actions at the
original window size once and checked the resulting screen marker in
each layout. This measures layout coverage. It leaves device-specific
navigation, repeated input at each width and mobile performance untested.

### Which issues changed the verdict?

We reran two earlier independent ConverterNOW repairs and the original
after restarting the app between versions. We selected `textHeight` and
`narrowText` as blocking findings. The column counts describe the narrow
layout at 2×.

| Category grid | Focused verdict | Evidence |
| --- | --- | --- |
| Original | Failed | Cropped captions at both widths. At 390 dp a caption needed 84.14 dp in 47.2 dp at `lib/utils/utils_widgets.dart:294:22`. |
| Two columns | Failed | The last letter of “Temperature” wrapped alone at 187 dp at `lib/utils/utils_widgets.dart:273:14`. |
| One column | Passed | Neither selected issue was reported. Fewer categories fit without scrolling. |

Adding `clippedText` also failed **all three** versions on a different
screen, the empty Length form at 1180 × 800 with 2× text. The audit
identified an input label at the bottom edge. A focused pass only
covers the checks selected and the content visible during the run.

* In **Notive** the original editor lost its Document Title marker at
  390 dp. The run stopped with four list previews and one incomplete
  editor preview. After applying an earlier drawer repair in the test
  copy, both cases ran. Opening “Apollo draft” exposed a **26.6 px**
  right overflow at `lib/widgets/common/word_style_editor.dart:845:14`
  at 390 dp and 2×. The empty editor lacked this overflow. Both screens
  had accessibility findings.
* In **Streak** the To-Do and Today assertions passed. Both screens
  had missing labels and low contrast. A narrow To-Do sample reported
  an icon at 2.86:1 and located it at `lib/app/classic_nav_bar.dart:302:15`.
* A negative control required ConverterNOW's desktop drawer item during
  a narrow measurement. FlutterPilot reported incomplete evidence at
  the first sample, stopped before the next action and restored the
  original 1264 × 681 window.

### Cost on the original ConverterNOW build

| Review | Verdict | Previews | CLI JSON bytes | Wall time |
| --- | --- | ---: | ---: | ---: |
| Final screen only | Passed | 4 | 2,843 | 3.858 s |
| All cases, default advisories | Passed | 12 | 4,179 | 6.478 s |
| All cases, focused rules | Failed | 12 | 4,234 | 6.928 s |
| Grid and final screen, focused rules, previews off | Failed | 0 | 2,765 | 4.023 s |

Each row is one warm-session observation including CLI overhead. JSON
sizes exclude separately stored images and do not measure model tokens.
For the last row we set `"checkpoints":{"Categories":"gridtile-0"}` and
`"preview":false`. That smaller review still caught the cropped captions.

## Live agent trials on Android

On December 22, 2026 we used two instrumented public apps from the
[Android field trials](android-field-trials.md). Each started in a warm
debug session on a read-only Android emulator with software rendering.
We used Codex CLI 0.179.0, its default model selection and an ephemeral,
read-only builder. We provided the plans, the starting screens and the
source paths. FlutterPilot drove the UI and collected screenshots. The
builder received textual evidence without images. No planner or reviewer
was part of these runs.

### Fresh proposals with the Codex adapter

| Task | First attempt | Result after at most one repair | Input | Output | Total tokens | Wall time |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| ConverterNOW `0b5da2b` on API 30, 360 × 752 | 3 of 3 cases | Passed immediately | 20,984 | 1,473 | 22,457 | 40.923 s |
| Notive `8423e8d` on API 37, 411 × 923 | 1 of 3 cases | Incomplete after repair, files restored | 52,978 | 5,983 | 58,961 | 136.393 s |

These are individual observations with different tasks. Wall time covers
the CLI invocation, including model calls and verification. Both runs
reported zero cached tokens. Agent time was 37.718 s for ConverterNOW
and 75.463 s plus 57.304 s for Notive. Neither run measures release
frame performance or predicts a general success rate.

* **ConverterNOW** filtered localized category names with mixed case,
  showed the empty result and restored the grid on clear. The final
  checkpoint ran again at 2× text. Spacing and spare grid space remained
  advisories. Static analysis of the two selected files passed.
* **Notive** rejected a whitespace-only name. The field then showed
  “Weekend” while Create stayed disabled. The repair failed during hot
  reload because a `LayoutBuilder` could not report intrinsic dimensions
  for an `AlertDialog`. No new validation ran on the repair. We verified
  the restored files and hot-restarted the app with zero new errors before
  acknowledging the interrupted run. We subsequently added targeted builder
  guidance for [controller updates](https://api.flutter.dev/flutter/widgets/TextEditingController/clear.html)
  and [dialog sizing](https://api.flutter.dev/flutter/material/AlertDialog-class.html).
  Its effect on new generations remains unmeasured.

### Isolating edit failures from model failures

In an earlier diagnostic, we supplied selected source excerpts and a
smaller prompt through a separate adapter. Both proposals stopped before
writing. All 15 replacements (2 and 13) matched uniquely after adapting
LF in the proposals to CRLF in the checkouts. Replaying the same answers
without another model call gave these results.

* ConverterNOW passed the three cases in 4.434 s of workflow time.
  We separately tapped the filtered Area tile and checked that the
  square-meter field appeared.
* Notive passed the behavioral cases but failed the visual review. The
  name field lacked a persistent label, the icon picker was cramped and
  the editor **behind the dialog** overflowed by 347 pixels at 2× text.
  We expanded the brief to permit changes to the editor's empty state.
  We replayed the first proposal and let a live builder repair it using
  the measured failures. All three cases and the selected visual checks
  passed, with color advisories. A separate create and hot restart check
  retained the synthetic folder “Pilot garden”.

The original proposals consumed 18,030 and 20,420 tokens respectively.
The live Notive repair reported another 23,503 (22,272 input and 1,231
output). Its run included an unmetered replay, so FlutterPilot exposed
the known counts and omitted the run total. This repair used different
context from the fresh trial. The fresh Notive run used the expanded brief
and the synthetic folder already existed. We restored the trial sources.

### Repeat the fresh tasks

Use a disposable writer session with English labels and a reviewed
[builder configuration](../tool/feature_team/README.md#choose-source-files).
For the [ConverterNOW plan](fixtures/converter-filter-plan.json), start
on the category grid with `lib/pages/initial_page.dart` and
`lib/utils/utils_widgets.dart` selected. For the
[Notive plan](fixtures/notive-folder-plan.json), open Create New Folder
over the empty editor and select `lib/widgets/dialogs/create_folder_dialog.dart`
and `lib/widgets/common/word_style_editor.dart`. Use the corresponding
fixture in place of `plan.json`.

```sh
fp feature run plan.json --team /trusted/team.json --implement --apply --repeat-cases --repairs 1 --timeout 220 --agent-stats --json
```

The plans repeat only local field changes and checks. Neither commits a
folder. Both request current-screen checkpoints and a final large-text
sample, disable design learning and make `textHeight` blocking alongside
the default checks. A pass covers only these checks. Inspect the remaining
advisories and screenshots separately.

## Checking proposals before hot reload

On December 22, 2026 we tested [proposal checks](feature-workflow.md#check-a-proposal-before-writing)
on the same Windows workstation and the API 37 Pixel 10a. We used a
reconstruction of the earlier Notive failure. The original failed repair
was not retained.

### What reached the phone

We wrapped the existing content of Notive's Create New Folder dialog in
a `LayoutBuilder`. The guard rejected that proposal at
`lib/widgets/dialogs/create_folder_dialog.dart:166:18`. With zero repairs
the run ended after 243 ms, including the local adapter. Neither source
file changed. With one repair slot, a scripted adapter verified the
rejection and returned the previously successful two-file patch. Only
the replacement reached hot reload. The three cases passed in 4.961 s
for the whole workflow. This proves the recovery path with recorded code.
The first setup used a nonresident Flutter process, so we restored the
sources and repeated with a resident debug session.

A separate fresh Codex builder consumed **28,754 tokens** (25,594 input,
3,160 output). The proposal passed static checks. The first case passed,
then Create stayed disabled with “Weekend” in the field. We omitted
`--repeat-cases`, so the workflow stopped after this first live failure
and restored both files. Rollback could not confirm a clean reload. We
verified the file bytes, hot-restarted and checked for zero new errors.
The 76.325 s run preceded the new lifecycle hints. This is still an
unresolved first-attempt failure.

### A working change can look broken on an open screen

In a controlled variation of the previously working Notive patch we
moved the field's update logic from `onChanged` into a controller
listener registered by `initState`. Starting from the working version
kept an unrelated overflow in the original app out of the experiment.

| Check on the same Pixel | Field text | Create enabled | New Flutter errors |
| --- | --- | --- | ---: |
| After hot reload with the dialog already open | Weekend | No | 0 |
| After closing and reopening with the same code | Weekend | Yes | 0 |

[Flutter hot reload](https://docs.flutter.dev/tools/hot-reload) preserves
mounted state and skips initialization. The new guard flagged the changed
`initState` at `create_folder_dialog.dart:109:3` and allowed the edit.
This reproduces one possible cause of the earlier symptom. We cannot
attribute it to the fresh proposal without that source. Neither a screen
reopen nor a restart is performed automatically on this warning.

### Coverage and controls

We parsed `lib/` files except `.g.dart` and `.freezed.dart`, then checked
the same files after inserting an unrelated leading comment in memory.
The original Notive checkout contained parser errors in
`elegant_sidebar.dart`. The change comparison kept those existing
diagnostics from blocking unrelated edits. Respecting each app's SDK
lower bound also eliminated two spurious diagnostics on valid Dart 3.11
parameters in ConverterNOW.

| Checkout | Files | Unrelated changes blocked | Planted defects caught | Valid alternatives accepted |
| --- | ---: | ---: | ---: | ---: |
| Notive `8423e8d` | 38 | 0 | 3/3 | 3/3 |
| ConverterNOW `0b5da2b` | 34 | 0 | 3/3 | 3/3 |
| Streak `77ce294` | 375 | 0 | 3/3 | 3/3 |
| OpenDev `ac2305c` | 72 | 0 | 3/3 | 3/3 |

The 24 controlled drafts added a sample widget to one existing file per
app in memory. Each pair tested an unbounded dialog builder, an expanded
child in a scrolling column or an unfinished expression against a bounded
or complete version. ConverterNOW imports `package:material_ui/material_ui.dart`,
so its controls included a prefixed Flutter import. The checks do not infer
which widgets a third-party library re-exports. Only Notive ran on-device in this trial.
All app source changes were restored.

### Local cost

We compiled the original `3aa399a` and updated CLI on Windows with Dart
3.14.0. For each case we made two warm-up calls followed by 31 separate
process launches with alternating order. The package tests were running
in the background. The CLI clock measures staging after input decoding.
Wall time also includes process startup, input and output. No model or
device calls are included.

| Command or draft | Median inside check | Median wall | p95 wall | JSON bytes |
| --- | ---: | ---: | ---: | ---: |
| `feature patterns` before | — | 42.53 ms | 44.25 ms | 1,326 |
| `feature patterns` after | — | 48.92 ms | 52.04 ms | 1,326 |
| Recorded ConverterNOW draft | 1 ms | 50.51 ms | 53.25 ms | 84 |
| Recorded Notive draft | 3 ms | 52.78 ms | 56.52 ms | 102 |
| Rejected Notive layout | 2 ms | 51.67 ms | 55.01 ms | 325 |
| Notive listener warning | 2 ms | 53.04 ms | 57.47 ms | 336 |

The analyzer dependency increased the executable from 10,117,632 to
12,106,240 bytes. The unchanged command cost 6.39 ms more at the median.
Use the built-in check in `feature run` to avoid an extra process. The
offline command is for inspecting an edit without a live session. Neither
the timing trial nor the controlled replays establish a token saving.

## Rechecking a mounted Notive dialog

On December 22, 2026 we repeated the controller listener experiment above
on Notive `8423e8d` in a Pixel 10a emulator running API 37 at 411 × 923
logical pixels. The test used the previously repaired dialog and editor,
the [three-case plan](fixtures/notive-folder-plan.json) and a fixed
adapter that moved the update from `onChanged` to `initState`. Between
runs we restored the starting files, hot restarted the app, opened New
Folder and checked that three spaces left Create disabled.

Each initial observation passed the whitespace case. The field then
contained `Weekend` but Create was disabled at step 3 of Enable valid name.
There were no new Flutter errors. With the [reopen file](fixtures/notive-reopen.json)
the worker used Cancel and New Folder, then repeated the plan. All three
cases and the final double-text-size check passed. The color scheme
advisories remained. Each run recorded one builder call, zero repair calls
and `firstPass: false`.

| Consecutive run | Reopen and recheck | Whole feature run | Cases before | Cases after |
| --- | ---: | ---: | ---: | ---: |
| 1 | 5.451 s | 10.097 s | 1/3 | 3/3 |
| 2 | 3.991 s | 6.802 s | 1/3 | 3/3 |
| 3 | 3.700 s | 6.297 s | 1/3 | 3/3 |

These are elapsed times inside the worker and CLI. The medians were
3.991 s and 6.802 s. After tightening the checks for completed steps,
we repeated the successful case separately. The recheck took 3.388 s of
5.673 s overall. No live model ran in this experiment. These measurements
cannot establish a token saving, model success rate or general speedup.

| Control | Result |
| --- | --- |
| Omit `--reopen` | Failure with advice. No transition. |
| Select an unrelated widget type | Failure. No transition. |
| Keep working validation | Passed on the first observation. No transition. |
| Require 50 characters for a valid name | Still failed after reopening. The original source was restored. |
| Supply a missing open control | Incomplete. The rebuilt CLI identified step 4 while waiting for the open control. |
| Viewport could not be confirmed during one missing-control trial | Stopped at the first visual checkpoint before any reopen. We inspected and reset the app before rerunning that control. |

We restored both original checkout files and verified the restarted app
reported zero uncaught errors. The public app still had two small tap
targets on its original home screen. Use the [recheck workflow](feature-workflow.md#recheck-an-open-screen)
only where it is safe to discard input and repeat the cases.

## Diagnosing assertion failures on Android

On December 22, 2026 we exercised the [failure diagnostics](feature-workflow.md#diagnose-a-failed-assertion)
on the repaired Notive `8423e8d` dialog in a Pixel 10a API 37 emulator
at 411 × 923 logical pixels. We introduced each condition on a disposable
checkout, then restored the original files. No live model was involved.

* We made the dialog ignore the bottom view inset. Android reported a
  336 dp keyboard beginning at y = 587. Direct, batched and mixed chains
  identified the covered Create button. The title remained visible and
  a nonexistent key still returned `notFound`. A tap following a failed
  assertion was skipped. Closing the keyboard manually made the same
  button pass. We also confirmed exact text checks on the title and button.
* With an indeterminate progress bar, an expected result missing from
  the screen produced `loading`. A run with one repair authorized returned
  incomplete with zero builder calls. A fixed 50% bar let the same missing
  target and a wrong enabled state report their respective failures.
* Both listener trials started with `enabledMismatch`. The working change
  passed all three cases after one reopen and returned `passedAfterReopen`.
  The variant requiring 50 characters still failed at step 3 of case 2,
  reported `enabledMismatch` and rolled back. Color scheme advisories
  remained on the working version.

### Cost of a failed read-only chain

A failed assertion used to wait for possible late navigation even if no
action had run. We removed that extra watch for an assertion-only prefix.
The ordinary settle, tree diff, screen state and error feedback remain.
A preceding tap or edit still keeps its normal watch on failure.

Use the [assertion benchmark](../packages/fp_server/tool/benchmarks/README.md#failed-and-successful-assertions)
to repeat this protocol. We ran one `assert_widget` per `execute_action_chain` through a resident
writer session, rotating the three checks for two warm-ups and 15 measured
calls each. The keyboard stayed open. The CLI ran as a separate Windows
process for each call. Each column is a median. Both SDK versions already
emitted failure kinds. The only timed code change was the extra watch.

| Check | Before, wall | After, wall | Before, worker | After, worker | Median reply bytes before / after |
| --- | ---: | ---: | ---: | ---: | ---: |
| Covered button | 396 ms | 80 ms | 374 ms | 58 ms | 504 / 503 |
| Missing key | 398 ms | 75 ms | 377 ms | 53 ms | 493 / 492 |
| Visible field, passed | 65 ms | 75 ms | 43 ms | 54 ms | 300 / 300 |

A hot reload alone left the two failure medians at 396 and 391 ms. The
after column uses a hot restart to install the changed handler. The
successful check already skipped the extra watch and ran 10 ms slower
in the second sample. These are sequential debug sessions on one emulator.
The results apply to this path only. They do not measure release rendering,
token savings or whole-agent latency.

## Predicting overflow in Notive

We checked five controlled drafts against Notive `8423e8d` with the same
repaired Create New Folder dialog used for the assertion trials. Each
draft added a row or column immediately above the name field. We ran
[the offline check](feature-workflow.md#predict-layout-before-writing)
before writing, installed each variant in a disposable checkout, then
hot-restarted on a Pixel 10a API 37 emulator in debug mode (411 × 923 dp).
We opened the dialog, asserted its title and collected Flutter errors
and a screenshot. The three overflows matched both the predicted amount
and the proposed source location in `create_folder_dialog.dart`.

| Variant | Fixed demand | Available | Draft prediction | Flutter report | Line and column |
| --- | ---: | ---: | ---: | --- | --- |
| 248 dp box, 8 dp side padding | 260 dp | 232 dp | 28 dp | 28 right | 188:109 |
| 272 dp box, 12 dp side padding | 272 dp | 248 dp | 24 dp | 24 right | 188:110 |
| Short column | 60 dp | 48 dp | 12 dp | 12 bottom | 188:46 |
| Flexible second label | Flexible | 232 dp | No hint | No error | — |
| 276 dp box, 8 dp side padding | 260 dp | 260 dp | No hint | No error | — |

The fixed rows contained 132 and 116 dp boxes separated by 12 dp
(24 dp on the second row). For the flexible control, `Expanded` gave
the second label the remaining 88 dp. The two row controls rendered
identically. The keyboard appeared at different times in the captures.
The comparison uses Flutter's error reports, independent of keyboard timing.

In a separate `feature run --implement --apply --repairs 0` trial a scripted
builder put a bare `ListView` into the dialog's column. The new
`unboundedViewport` check rejected the draft at 188:15 before either source
file changed. We restored both files and confirmed a restart with zero
uncaught errors. No model was involved in these Android trials.

### Four-app draft controls

The [offline script](../tool/feature_bench/draft_layout.py) reads local
checkouts and submits in-memory edits to a compiled CLI. From the
FlutterPilot root, substitute your checkout paths.

```powershell
python -B tool/feature_bench/draft_layout.py --fp D:/bin/fp.exe D:/apps/notive D:/apps/converter D:/apps/streak D:/apps/opendev
```

It appends a comment to each nonempty app Dart file under `lib/`, excluding
`.g.dart` and `.freezed.dart`. It then proposes five pairs of changes to
each `lib/main.dart`, introducing a prefixed Flutter import for isolation.
One member of each pair introduces an unbounded viewport, a fixed overflow,
an unapproved font size, insufficient line height at 2×, or a row too wide
for the plan's phone viewport. The other fixes that single condition.
The script expects only the unbounded viewport to block the proposal.
Use checkouts with an ordinary entry file that allows a leading import.

| Checkout | Comment edits | New hints or rejections | Issues detected | Controls accepted without hints |
| --- | ---: | ---: | ---: | ---: |
| Notive `8423e8d` | 38 | 0 | 5/5 | 5/5 |
| ConverterNOW `0b5da2b` | 34 | 0 | 5/5 | 5/5 |
| Streak `77ce294` | 375 | 0 | 5/5 | 5/5 |
| OpenDev `ac2305c` | 71 | 0 | 5/5 | 5/5 |

OpenDev had one empty `router.dart`. We also replayed one recorded
Notive proposal and two ConverterNOW proposals. All three passed without
new layout hints. These controls check change detection and specific
patterns. They cannot estimate overall defect recall or the probability
of an agent delivering a polished app on the first attempt.

### Draft check cost

On the original Notive dialog, we added the first row above in memory and
timed `fp feature check - --json` without a plan. We alternated CLI builds
on Windows, with two warm-ups and 31 measured launches per build. Other
tests were running on the host. Wall time includes process startup and
JSON I/O. The CLI timer starts after input decoding. Bytes are the compact
JSON object without a trailing newline.

| Build | Median staging | Median wall | p95 wall | Median reply bytes |
| --- | ---: | ---: | ---: | ---: |
| `621be7b` | 1 ms | 57.01 ms | 63.94 ms | 101 |
| With predictions | 2 ms | 58.24 ms | 65.24 ms | 375 |

The one new warning cost 274 bytes. The check adds no model call or
MCP tool. Any savings from avoiding a failed build or a repair turn
remain unmeasured.

## Learning from nearby screens

[Local design examples](feature-workflow.md#find-local-design-examples)
use the same lexical scan as `fp feature context`. We compared the CLI
at `bf8037a` with the updated build. We used the same four public
checkouts as the draft controls above.

### A new section in Notive

In `lib/widgets/dialogs/create_folder_dialog.dart`, three columns began
with the same explicit label typography (14 sp, weight 500) followed by
8 dp of vertical space. The CLI cited lines 214 and 220. On a Pixel 10a
API 37 debug emulator we inspected Folder Name, Choose Icon and Choose
Color. All three had the expected size and weight. The name field began
8 dp below its label. The original dialog overflowed with the keyboard open.

We used a scripted builder, with zero repair calls, to add a Location
label and an All folders value. It parsed the two entries in
`context.design.conventions` from its actual builder request.

* The first proposal used the original form with a scrollable body. Both
  text assertions passed. The visual review found 40 undersized targets
  and two contrast failures. The workflow restored the files. The original
  dialog still overflowed, so we checked the restored sources and running
  app before acknowledging the incomplete run.
* The second proposal included the previously recorded dialog and editor
  repairs along with the new section. It passed the same checks in
  2.903 s. `inspect_widget` measured Location at 14 sp, weight 500,
  y = 210 and height 20. All folders started at y = 238, leaving 8 dp.
  There were no new exceptions. The review still flagged colors outside
  the scheme and the lighter value text (400 versus 500) as advisories.

Both runs used the same visible-text assertions, default visual gates and
`visual.learn: "off"` for runtime style learning. We restored the original
files, restarted and verified the app was back at its starting screen.
This tests delivery of source evidence and the rendered result. It does
not measure a model's ability to choose or implement a design.

### Holding out an entire file

To simulate a new page, we copied each app's manifest and Dart sources
to a temporary directory, omitting `.g.dart` and `.freezed.dart`. For
each direct Dart file in the selected directory we removed that file from
the copy and ran `fp feature context --focus FILE --changed FILE --json`.
We verified that no suggestion cited the missing file, restored it and
repeated for the next file. For scoring, a separate Dart analyzer AST
walk of the originals compared direct, readable role values with the
suggestions. We counted occurrences, including multiple uses on a page.
Missing roles and expressions we couldn't compare have no score.

Of 54 held-out files, 30 were OpenDev views, 14 were Streak habit pages,
nine were ConverterNOW pages and one was the Notive dialog. Only OpenDev
had comparable matches in this sample. Streak got gap suggestions for
11 files without an equivalent readable gap in the hidden file. The two
other apps had no suggestions after hiding the source.

| OpenDev role | Matched | Comparable |
| --- | ---: | ---: |
| First text style in a row | 23 | 27 |
| Toggle button radius | 6 | 6 |
| Container margin | 6 | 7 |
| Gap after the first label in a column | 4 | 5 |
| Input border radius | 0 | 3 |
| **Total** | **39** | **48** |

For example, the 8 dp input border suggestion conflicted with all three
explicit outlines in the UUID view (12, 4 and 12 dp). A first text in a
row could also be body text rather than a heading. These differences
explain why the rules are suggestions. The sample cannot establish
accuracy across apps.

### Context cost

We ran `fp feature context --focus FILE --changed FILE --json` on Windows
with the original files present. Each CLI build had two warm-ups and 21
measured process launches per app, alternating order. The table gives
median wall time and compact reply bytes without a final newline. Package
tests ran in the background. Explicit `--changed` avoids timing Git.

| App and focus | Before | After | Bytes before | Bytes after |
| --- | ---: | ---: | ---: | ---: |
| Notive · `lib/widgets/dialogs/create_folder_dialog.dart` | 79.50 ms | 82.04 ms | 7,861 | 8,477 |
| ConverterNOW · `lib/pages/initial_page.dart` | 70.41 ms | 71.10 ms | 8,701 | 8,801 |
| Streak · `lib/features/habits/pages/habit_form_page.dart` | 328.03 ms | 336.60 ms | 8,087 | 8,402 |
| OpenDev · `lib/views/base64_view.dart` | 77.97 ms | 80.87 ms | 3,734 | 4,410 |

For Streak the six returned components included three used on the form
before and six after. The new list included `MinimalTitle`,
`ExpressHeadline` and `AppTextField` with local examples. ConverterNOW
received locally ranked components without a style rule. No new MCP tool,
model request or persistent index was added. Reply sizes exclude any
adapter instructions and do not measure model token usage.

## Correcting a measured style regression

We exercised [opt-in local correction](feature-workflow.md#restore-a-measured-style-regression)
on a disposable Notive `8423e8d` checkout with the previously repaired
folder dialog. The Pixel 10a API 37 debug emulator was 411 × 923 dp. We
opened Create New Folder and asked a scripted builder to shorten the
title to New folder. Each proposal also introduced a single unintended
change to a repeated widget. The assertion checked the new title.
`visual.learn` was `enforce`, with one repair slot and no reviewers.

| Drift in create_folder_dialog.dart | Location | Visible controls | Restored value |
| --- | --- | ---: | --- |
| Emoji font size changed to 12 sp | 363:34 | 18 | 18 sp, weight 400 |
| Emoji tile radius changed to 12 dp | 351:30 | 17 | 8 dp |
| Color swatch padding changed to 8 dp per side | 409:26 | 11 | 4 dp per side |

Each pair used the same compiled CLI and local team. In the control
run the builder returned the reverse style edit on its second call.
With `--fix-style` the CLI recovered the original literal locally.
Both runs performed two verifications. We checked the resulting file
bytes against the intended title-only change and then restored the
starting state before each new run. Neither arm passed on the first
attempt. Colors outside the scheme remained advisory.

### Local builder cost

The scripted builder recorded the size of each JSON request on stdin.
Each arm had one warm-up followed by five measured runs per change,
alternating execution order. Medians below include all builder requests
for one run. Workflow time includes live verification but excludes CLI
startup. Other tests were running on the host.

| Change | Builder calls before / after | Request bytes before / after | Median workflow ms before / after |
| --- | ---: | ---: | ---: |
| Font size | 2 / 1 | 17,420 / 8,006 | 4,610 / 4,196 |
| Radius | 2 / 1 | 17,407 / 8,006 | 5,690 / 5,554 |
| Padding | 2 / 1 | 17,322 / 7,970 | 2,838 / 2,788 |

The local path avoided one adapter call and about 54% of builder input
bytes per run. No live model participated. These bytes do not measure
token use or billing. Timings varied widely. The slowest local radius
trial took 8,450 ms. The data cannot establish a general speedup.

### Controls and coverage

* When the builder proposed `fontSize: 6 + 6`, Flutter measured 12 sp.
  The CLI declined to rewrite the expression. The normal repair builder
  received the evidence, restored the value and passed.
* In the first padding series, the Android keyboard grew from 336 to
  423 dp. It covered the swatches before the reference audit. The run
  then learned three groups instead of five and passed the title check
  without testing swatch padding. We discarded that interrupted series
  and repeated the entire padding comparison with the keyboard closed.
  The first two series used an open keyboard.
* We added `--require-style padding` and tested the guard separately with
  a simulated 465 dp keyboard inset. Only radius and type were enforceable.
  The run returned incomplete with zero builder calls and unchanged source.
  With the inset cleared, the same plan restored and remeasured padding
  on 11 controls. Requiring a property does not pin a specific widget.

We restored both original app files and verified a hot restart with no
uncaught errors. These trials establish a narrow correction path for
existing widgets with stable source locations. They do not evaluate
new screen composition or general visual quality.

## Grouping on new guide screens

We added a temporary three-section guide to two Android debug apps. Each
opened from a new help button. Notive `8423e8d` used a Column per pair in
its Notes guide. ConverterNOW `0b5da2b` used one flat Column in Conversion
tips with its own Material library. Both ran on a Pixel 10a emulator
(API 37, 411 × 923 dp). We used the apps' own themes and tested at the
normal scale and 2×. The guide designs and defects were introduced for
this trial. The original home screens produced no `sectionSpacing` hint.

### What the checks caught

| Draft | Observed outcome in both apps |
| --- | --- |
| No keys, 16 dp inside pairs, 8 dp between sections | The ordinary design audit identified the second heading and measured the reversed gaps at both scales. A feature run passed with an advisory. Adding `"failOn":["sectionSpacing"]` failed it. |
| Uniform 8 dp gaps everywhere | Both the automatic hint and the keyed rule flagged the ambiguous boundary at the normal scale. |
| Reversed gaps plus a body-style second heading, a centered second paragraph and an accent-colored third paragraph | The title and three heading assertions passed. `sectionStack` failed at both sizes and matched `title2` to `body1`. The same result identified the other affected positions. |
| 8 dp inside pairs and 24 dp between sections, with consistent styles and aligned starts | Both sizes passed the rule. The existing theme colors still produced `outsideScheme` advisories. |

The [sample plan](fixtures/section-stack.json) targets the Notive guide
when open. See [the section rule](feature-workflow.md#check-heading-and-paragraph-groups)
for inference limits and design choices.

For the mixed failures we ran `fp feature run` with one repair slot per
app. A scripted builder checked the request for the measured gaps and
secondary findings before returning a prepared edit. Each run used one
builder call and two verification attempts. We compared the repaired
source bytes with the intended versions, restored the original files
and confirmed clean hot restarts. This demonstrates the information
available to a builder. It does not measure a model's ability to design
or repair a screen.

### Cost of the explicit rule

On the corrected ConverterNOW guide, we alternated a design audit with
and without `sectionStack`. We used the same warm named session at the
normal scale, with no previews. Both paths ran automatic discovery where
applicable. After two warm-up pairs we measured 12 pairs, alternating
which ran first. Each check took one call to `audit_screen_health`.

| Mode | Median tool time | Median CLI round trip (range) | CLI JSON bytes |
| --- | ---: | ---: | ---: |
| Design audit | 145.5 ms | 171 ms (141–198) | 1,472 |
| With the explicit rule | 156.5 ms | 180.5 ms (156–215) | 1,797 |

The observed median difference was 9.5 ms and the response grew by 325
bytes. Other tests were running on the host and the timing ranges overlap.
The comparison does not isolate automatic discovery overhead or estimate
model token use. The full all-platform MCP tool list grew by 26 bytes
(42,512 to 42,538), with 67 tool names unchanged.

## Comparing Appearance settings in ConverterNOW

We opened the existing `/settings` page in ConverterNOW `0b5da2b` on a
Pixel 10a Android API 37 emulator. The debug view was 411 × 923 dp.
The untouched page produced no panel hints. The English
[comparison plan](fixtures/settings-panels.json) asserted four labels
and the `language` key. Its checkpoint used both the current scale and
2× text. Only `panelAlignment` was promoted to a blocking finding.

We kept the app's own controls, theme and handlers. We introduced a
wrapper around the settings rows. An early test with colored DecoratedBoxes
raised Flutter's warning about hiding ListTile ink effects. We removed
that variant and restarted. The comparison used nested Material Cards
with zero elevation instead. A local script returned prewritten patches.

| Layout | Directional outer insets | Decoration | Scored findings across both scales |
| --- | --- | --- | ---: |
| Seeded draft | 56 dp start, 16 dp end, plus 12 dp at the start of Theme | Two Cards | 16 |
| Alignment repair | 56 dp start and 16 dp end for every row | Two Cards | 13 |
| Single layer | 16 dp on both sides | One Card | 11 |

At the normal scale the Theme row was 327.43 dp wide against 339.43 dp
on four peers. The five outer layers added 80 dp in height. At 2× only
three complete rows fit. The outlier still left two matching peers and
all three rows had excessive insets and nested surfaces. The check
located the Padding in `settings_page.dart`. The measured widget itself
was a ListTile created in a shared helper.

### A false regression at large text

An initial comparison rejected both candidates and restored the draft.
Fixing the outlier made a third row match its peers at 2× and exposed
previously unreported decoration. The more compact proposal also brought
the Theme color swatch into view. Its 18 dp padding and explicit color
were already visible at ordinary scale. Counting them as new regressions
blocked that proposal.

We separated the alignment and decoration checks, then added
[matching across text scales](feature-workflow.md#when-more-content-fits-at-large-text).
For the final comparison the temporary wrapper lived in a helper below
the original source. Changing it left the existing swatch and banner
locations stable. The strict count check still applies when locations
shift. The two advisories remained in the single-layer total.

| Scripted proposal order | Selected | Fresh confirmation | CLI wall time |
| --- | --- | --- | ---: |
| Alignment, single layer | 2 | Passed | 9.12 s |
| Single layer, alignment | 1 | Passed | 8.37 s |
| Single layer with changed swatch padding, single layer with original padding | 2 | Passed | 8.37 s |

In the third run, changing 18 dp to 22 dp left both candidates with
11 findings. The changed version failed the comparison because the
additional large-text spacing advisory could no longer be matched to
the original measurement. Each run used two builder calls and four
verifications including the baseline and a fresh check of the selected
patch. The winner matched the intended file bytes in all three runs.
We opened and dismissed the language picker on the selected screen.
We restored the original source, hot restarted and checked the original
settings page with no new errors.

These are seeded variants on one existing page. The counts include
repeated advisories at each scale. They measure specific layout checks.
Overall aesthetic quality, live model performance and token savings
remain unmeasured.
