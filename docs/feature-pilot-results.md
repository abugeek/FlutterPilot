# Feature workflow field notes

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
