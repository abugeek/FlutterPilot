# FlutterPilot on Android emulators

On 2026-12-22 we drove ConverterNOW, Notive and Streak through the MCP server
on two Android emulators. All six workflows reached their final checks. The
tests exposed a tap through an Android keyboard, a misleading Back result
and a slow wait after a successful edit. One emulator needed a rendering
workaround. The [public app report](public-app-trials.md) pins each GitHub
revision and describes the app setup and the Notive database repair.

## What an agent could see and do

| App | Android 11, API 30 | Pixel 10a, API 37 |
|---|---|---|
| ConverterNOW | The native screenshot showed a keyboard over Search and Calculator. The Flutter preview still showed both. Before the fix FlutterPilot listed nine controls and tapped Search through the keyboard. Afterward it listed seven and refused the covered point (40, 712). | The keyboard covered 336 dp. The control search excluded Search, a visibility assertion failed as expected, and tapping Search by name closed the keyboard and opened the picker. Back in a chain closed the keyboard and preserved the 1.5 km result. |
| Notive | The editor overflowed to the right by 125.0 and 186.7 logical pixels in two rows. Collapsing its sidebar made editing possible. | The same rows overflowed by 73.6 and 135.3 logical pixels. Back dismissed the keyboard at the root route. A mixed chain returned all seven controls after filtering the file list. |
| Streak | With the keyboard up the editor offered four controls. Back restored eleven, leaving the editor open at depth two. | Back in a chain restored sixteen controls from seven. The title and note passed two exact assertions before saving. |

On **both emulators**, Notive saved “Field notes” with body “Android keyboard
test”. A hot restart, a screen check and an independent SQLite read confirmed
persistence. The overflowing rows came from `word_style_editor.dart` at lines
246 and 848. Streak showed “All done today!” and Hive recorded “Walk home”,
“After work” and one completion. Both Today screens had 16 small tap target
warnings. These are app findings, and the app layouts were left unchanged.

## Speed and response size

Each timing is the bridge's elapsed milliseconds for one MCP call, shown as
median / p95. These are warm debug runs using a compiled server on Windows
with WHPX, Flutter 3.50.0 and Dart 3.14.0. The Pixel column is an independent
replication of the updated behavior. We only measured a baseline on API 30.

| ConverterNOW operation | API 30 before | API 30 after | Pixel after |
|---|---:|---:|---:|
| Change Celsius and check Fahrenheit, 21 calls | 425 / 461 | 115 / 169 | 115 / 129 |
| Set 1500 m and check 1.5 km, 20 calls | 409 / 428 | 99 / 113 | 99 / 106 |
| Check 1.5 km only | 3 / 4 | 3.5 / 7 | 3 / 5 |
| List compact controls | 5 / 7 | 5 / 12 | 5 / 7 |
| Read summary | 8 / 13 | 8.5 / 16 | 8 / 12 |

The changing-input baseline includes keyboard handling and precedes removal
of the extra quiet wait. All 21 exact checks passed per run. A second Pixel
run during a concurrent package test measured 232 / 305 ms. Host load
matters. We discarded an interrupted length run and repeated it after
stopping concurrent tests.

The length comparison starts before the keyboard changes. It repeats an
identical value, with one warmup round excluded. On API 30 the median compact
list fell from 161 to 143 tokens and the edit plus assertion fell from 77 to
63 tokens. Counts use o200k_base on response text, excluding the bridge
header, structured data and images. There was no consistent speedup for
reads. These numbers measure tool latency and output size. They say nothing
about release frame rates, model reasoning time or one-shot design quality.

## Reproduce the edit test

Use a disposable checkout and emulator. Enable the on-screen keyboard even
with a hardware keyboard connected. Start a debug build, use a dedicated
[bridge](../packages/fp_server/tool/benchmarks/README.md), call
`get_app_summary(setup: true)`, open Temperature and tap the Celsius field.
Enter 100 and confirm 212 and a visible keyboard. Run the following from
`packages/fp_server/tool/benchmarks` with the bridge port set below.

```python
from runtime_benchmark import call, measure

port = 8765
times = []
for c, f in [("0", "32"), ("20", "68"), ("100", "212")] * 7:
    ms, response = call(port, "execute_action_chain", steps=[
        {"tool": "enter_text", "arguments": {"key": "TEMPERATURE.celsius", "text": c}},
        {"tool": "assert_widget", "arguments": {"text": f, "exact": True}},
    ])
    if "2/2 steps done" not in response or "Keyboard covers" not in response:
        raise RuntimeError("Check failed or the keyboard closed")
    times.append(ms)
print(measure(times))
```

The SDK converts the bottom inset from physical to logical pixels using the
view's device pixel ratio. A named tap can hide the keyboard and find the
control again. A coordinate tap refuses a covered point because the layout
can move. The inset check depends on Android reporting a bottom inset.
Floating keyboards, other system overlays and real phones remain untested.
The shorter wait applies to successful text and assertion batches ending in
a check. For asynchronous effects, wait for the actual result explicitly.

## Build and emulator notes

- The smaller emulator used a 720 × 1600 display at 2×. ConverterNOW and
  Notive had a 360 × 752 Flutter viewport and Streak used 360 × 800. The
  Pixel used 1080 × 2424 at 2.625× with the API 37.1 x86-64 system image.
- Only the disposable app copies changed. ConverterNOW skipped private
  release signing for the debug build. Currency fetching showed TLS errors,
  so the tests used offline length and temperature conversions.
- Notive and Streak needed newer Android build tooling. We used Android
  Gradle Plugin 9.3.1 and Gradle 9.5. Streak and a local copy of home_widget
  used compile SDK 37 and Java/Kotlin 17. The first Streak APK ran on API 30
  despite a later dependency metadata error in that build. The rebuilt APK
  passed the build and ran on the Pixel.
- The Windows emulator process crashed twice when opening Notive's editor
  on the Pixel. We completed Notive and Streak on a fresh read-only boot
  with `-gpu swiftshader -feature -Vulkan` and Flutter flags
  `--no-enable-impeller --enable-software-rendering`. The cause of the
  emulator crashes remains unresolved. ConverterNOW timings used the original
  rendering configuration.

## Feature checkpoints and repair selection

On December 22, 2026 we used the same ConverterNOW revision on fresh,
read-only Android 11 and Pixel 10a emulator boots. Both used SwiftShader,
software rendering and a visible Android keyboard. We launched the debug APK
using `flutter run` and connected a compiled FlutterPilot writer session to
each VM. These are interactive debug timings from a Windows host.

### The keyboard race

On both emulators the original three-step plan confirmed exactly 1.5 km
after entering 1500 meters. Its first layout sample saw a zero keyboard
inset. Android opened the keyboard during the 2× measurement, which
invalidated the comparison. Both attempts stopped with five previews and
incomplete evidence. Checking again on the settled screen proved that the
keyboard was now open and the conversion was still correct.

The SDK now remembers a new mobile focus request from `enter_text`. The
first layout review observes the inset for up to 40 intervals of 40 ms,
ending early after three unchanged intervals with a positive inset. It
does not type again or reopen the keyboard. A regular check can proceed
with a zero inset, while `keyboardOpen` requires an actual positive device
inset. The original plan subsequently collected all six samples on both
devices, including the final two with matching insets.

The [Android plan](fixtures/category-android.json) explicitly requires
`keyboardOpen` for the last case only. We ran it four times per emulator
after hot restarts. Each run verified the grid, empty Length screen and
exact conversion result. Across all eight runs we collected **48 of 48
samples**. Every run still failed the selected visual rule for cropped grid
captions. The table reports the elapsed CLI command including six previews
per run, excluding restarts and setup.

| Target | Flutter viewport | Keyboard inset at both scales | Wall time, ms | Median |
| --- | --- | ---: | --- | ---: |
| Android 11 | 360 × 752 | 205 dp | 5262, 3989, 4131, 4261 | 4196 ms |
| Pixel 10a | 411 × 923 | 336.38 dp | 4650, 5051, 5739, 4971 | 5011 ms |

The previews contain Flutter's surface. Android draws the keyboard
separately. Verification uses the device inset and the app's layout.
Floating keyboards and physical phones were outside this trial.

### Which repair survived?

We opened the grid and ran an [assertion-only comparison](fixtures/category-repairs.json)
with two earlier independent builder submissions. A local adapter returned
each patch against the original files. No new model calls were required.
At 390 dp and 2× the earlier [desktop trial](feature-pilot-results.md#checkpoints-across-a-feature)
showed two columns for K and one for J. Both adapt to available width.
We ran both orders on each emulator. Each run included the baseline, two
candidates and a fresh check of the selected patch.

| Target | K then J | J then K | Observed results |
| --- | --- | --- | --- |
| Android 11 | K in 6.217 s | J in 5.676 s | Both used one column at 2×, with zero issues reported. Ties favored the earlier candidate. |
| Pixel 10a | J in 7.189 s | J in 7.451 s | K had three clipped elements and an isolated final letter in “Temperature” at 2×. J passed with zero reported grid issues. |

We then ran the full conversion flow with J on each device. Both passed
the selected rules with six samples. Spacing and palette advisories
remained in the converter. The layouts display fewer categories at once,
and the measurements cannot determine which design users prefer. That
[comparison](feature-workflow.md#compare-independent-repairs) used one
selected device at a time. A single small device would have missed the
larger phone's failure. We restored the two edited app files byte for byte.

### Joint repair comparison

We repeated the [category grid plan](fixtures/category-repairs.json) using
[two named writers](feature-workflow.md#compare-repairs-across-devices)
from one ConverterNOW checkout. Each command checked both Android emulators
concurrently. A local adapter returned the earlier K and J edits unchanged.
No model calls were included. We reversed the primary session and proposal
order together and ran both orders again after the interruption test.

| Patch | Android 11 at 2× | Pixel 10a at 2× | Joint result |
| --- | --- | --- | --- |
| Original | One short text box | Two clipped labels and one short text box | Repair needed |
| K | No findings | Three clipped elements and one isolated letter in “Temperature” | Rejected |
| J | No findings | No findings | Selected |
| J reapplied | No findings | No findings | Confirmed |

All six runs selected J. Each run produced 16 measurements across four
rounds, two devices and two text scales. At 1× there were no findings.
The first pair took 11.168 s and 11.726 s. The second pair took 5.933 s
and 6.086 s. We repeated both orders after tightening worker validation
and relaunching the emulators. With package tests also running, the last
pair took 21.544 s and 14.755 s. Each time we checked the selected files
against J and restored both originals byte for byte. The two layouts
trade density for legibility. A clean result
covers only the selected checks.

**Verification cost.** We also timed six paired checks of the original
failing layout with warm sessions. We alternated the execution order.
Each side of a pair measured four samples and wrote four local previews.
The serial measurement sums two CLI invocations. The joint measurement
uses one `feature run` with `--also`. Both include process startup and
exclude building, starting sessions and generating proposals.

| Invocation | Wall times in ms | Median | Median JSON stdout |
| --- | --- | ---: | ---: |
| Two sequential | 2011, 1461, 1470, 1424, 1391, 1414 | 1442.5 ms | 3224 bytes |
| One joint | 901, 864, 1014, 954, 882, 1077 | 927.5 ms | 2301 bytes |

Median time fell by 35.7% and output size by 28.6% on this host.
After adding the check for omitted states and viewports, we repeated
six pairs with the final CLI and the other test suites finished. This
time we also counted each raw UTF-8 JSON response with tiktoken 0.14.0
using the o200k_base encoding. We summed both response counts for the sequential runs.

| Invocation | Wall times in ms | Median | Output tokens per pair | Median tokens |
| --- | --- | ---: | --- | ---: |
| Two sequential | 1319, 1044, 1070, 1047, 1032, 1161 | 1058.5 ms | 946, 952, 943, 951, 946, 949 | 947.5 |
| One joint | 659, 657, 619, 591, 644, 797 | 650.5 ms | 654, 649, 652, 648, 655, 651 | 651.5 |

The final six pairs used **38.5% less median wall time** and **31.2%
fewer median output tokens**. Median byte counts were unchanged from the
first set. These measurements cover CLI output only. They exclude image
tokens, saved reports, tool schemas, agent prompts and model responses.

**Interruption.** We stopped the Pixel writer after the baseline as the
builder returned its first proposal. The run waited for Android 11, restored
the source, reloaded Android 11 and skipped the lost writer. It returned
`incomplete` with `needsInspection`. We reconnected the Pixel, checked
both screens and the original files, and acknowledged the run without
replaying any action.

### Keeping more categories visible

We next compared J with a new alternative V in the disposable ConverterNOW
checkout. Both kept the original 18 sp label style and 55 dp icons. At 2×,
J stacked the icon above the label in a single column. V placed it beside
the label where the single column was at least 300 dp wide, measuring
the tallest wrapped caption at the user's scale. Both passed the selected
checks. The original grid had four findings across the two devices.

| Fully visible slots out of 20 | Original | J | V | V confirmed |
| --- | ---: | ---: | ---: | ---: |
| Android 11, 1× | 6 | 6 | 6 | 6 |
| Android 11, 2× | 6 | 3 | 5 | 5 |
| Pixel 10a, 1× | 15 | 15 | 15 | 15 |
| Pixel 10a, 2× | 15 | 5 | 9 | 9 |

[Grid capacity](feature-workflow.md#keep-grid-items-in-view) broke the
tie in favor of V, which kept 35 of 42 originally visible slots across
four measurements. J kept 29. We reversed both the primary device and
proposal order. The same repair won again. The two joint runs took
9.105 s and 7.597 s using a local adapter with prepared edits. These
times exclude generating the proposals.

With V still applied, [the full conversion plan](fixtures/category-android.json)
passed all three cases on each emulator. The final samples at both scales
kept the software keyboard open at 205 dp and 336.38 dp respectively.
Spacing and palette advisories remained on the Length screen. We restored
both original files byte for byte. This experiment measures how much of
the collection fits and verifies a specific interaction. It cannot
establish user preference.

### List design checks in Notive

We opened the instrumented Notive Explorer on the Pixel 10a. We then
temporarily rendered six synthetic notes in the sidebar, first with
Notive's own `NoteListItem` and then with controlled ListTile variants.
The seeded issues are test cases we introduced. No notes were saved.

| Sidebar | New design hints |
| --- | --- |
| Original Explorer | None |
| Notive note cards with subtitle, metadata and menu | None |
| One card per simple action and one 24 dp inset among five 16 dp insets | `cardStack` measured 48 dp of total vertical overhead. `rowAlignment` found the 8 dp shift. |
| Matching titles and subtitles, same inset outlier | `weakHierarchy` measured 14 dp at weight 400 and suggested the local `titleSmall` at 14 dp and weight 500. `rowAlignment` still fired. |
| Aligned titles using the local title role | None |
| Original Explorer restored byte for byte | None |

This table covers only the [three list checks](feature-workflow.md#review-repeated-list-rows).
The original screen also had existing accessibility and theme findings.

### Reloads across different clocks

The Android fixture exposed a false clean result on the first frame after
hot reload. The Android 11 emulator's clock was about 350 ms behind the
host. One missed reload took 331 ms. An exception from the new code could
therefore have a timestamp earlier than the host's reload start.

The existing pre-reload liveness check now reads the SDK's per-isolate
error counter. The server treats an error as old only when its counter
belongs to that isolate and falls at or below the captured value. A new
isolate or an unknown counter leaves the error visible. The app summary,
error list, resource reads and reload result use the same boundary. Older
SDKs and zero-code apps retain the timestamp fallback.

The Android end-to-end test now checks that the first Back dismisses a
visible keyboard before a second Back leaves the page. The fixture keeps
its lower actions scrollable and deliberately introduces an overflowing
row on reload. The first reload detected the overflow and the next one
cleared it with the host and emulator clocks still out of sync.

For long sessions, summaries now show the newest five error entries.
Action feedback counts arrivals even after the ten-entry error buffer
fills. Clearing the buffer discards unread entries without resetting the
counter. A regression test covers 13 errors, another error after eviction,
an explicit clear and a fresh error.

### Reusing styles across sessions

On Android 11 at 360 × 752 dp we [saved a named reference](feature-workflow.md#reuse-design-references-across-sessions)
for ConverterNOW's Categories screen and saved Length after a passing
check on `LENGTH.meters`. We stopped the app and writer. Offline context
could still recover Length's six matching rows. The Notive checkout
returned no ConverterNOW references.

We launched a new process and writer, opened Area and disabled live
starting-screen learning to isolate the saved examples. A scripted local
team received the references and changed the shared unit row's horizontal
padding from 15 to 16 dp in `lib/utils/utils_widgets.dart`. The audit
compared three properties and reported one advisory difference against
Length. The scripted reviewer rejected the change. Rollback restored the
original bytes and reloaded the app. The rejected run left Length intact.
On the next run, `AREA.squareMeters` passed and all three properties
matched. We saved Area as the third reference.

Changing the additional scope file `lib/main.dart` invalidated only Area.
Editing the shared widget file invalidated all three references. A save
from the outdated running app was refused. Restoring the files restored
the references. This exercise tested the data passed between roles and a
controlled regression. It did not measure an AI model's design judgment.

For each command we ran eight warm pairs with the compiled CLI, alternating
the order of the default and `--no-design-memory` after one warmup per
configuration. The table gives medians for wall time and JSON stdout
tokens counted with o200k_base. The run checked Area with a visible widget
assertion and a checkpoint. Context used `--focus UnitWidget`.

| Version and command | Memory off | Memory on | Added tokens |
| --- | ---: | ---: | ---: |
| Initial run | 342 ms / 363 tokens | 352.5 ms / 376 tokens | 13 |
| Initial context | 78.5 ms / 2,358 tokens | 80 ms / 2,732 tokens | 374 |
| Final run | 369.5 ms / 364 tokens | 370.5 ms / 378 tokens | 14 |
| Final context | 107 ms / 2,359 tokens | 108 ms / 2,571 tokens | 212 |

Filtering out unrelated category styles reduced the added context by
43%, from six examples to three. The final run added 46 bytes to stdout
and reused the existing audit. Small timing differences varied with host
load. These measurements exclude model calls, prompts, tool schemas and
image tokens.

### Choosing between grid repairs

We drove a disposable ConverterNOW build on Android 11 at 360 × 752 dp
using the [category plan](fixtures/category-repairs.json) and a saved
Categories reference. The existing two-column grid used 180 dp rows.
The tallest measured icon and caption group spanned 87.65 dp. At normal
text size, `gridSpace` suggested trying 144 dp rows. At 2×, the caption
needed 81.29 dp in 67.2 dp and only the height warning appeared.
A separate controlled change moved one icon 8 dp to the right. The
audit located row 1, column 1 and reported the measured offset.

The scripted builder sized rows for the longest caption and switched to
horizontal icon and text layouts when only one column fit. The last
variant reduced the single-column row's extra height from 24 to 12 dp.
The table counts complete grid slots before scrolling.

| Variant | Normal | 2× text | Caption weight | Height warning |
| --- | ---: | ---: | ---: | --- |
| Original | 6 | 6 | 400 | Yes at 2× |
| A | 8 | 5 | 500 | No |
| B | 8 | 5 | 400 | No |
| C | 8 | 6 | 400 | No |

In [repair comparison](feature-workflow.md#break-repair-ties-with-saved-styles)
B won against A in both orders. The rendered 18 sp caption matched the
saved weight. With `--no-design-memory` and A first, A won. C beat B
on retained cells and passed fresh confirmation. The extra two normal
slots do not offset losses at 2×. The implementation caps retained
cells at the baseline in each layout. We restored the original files
after each experiment.

Five warm pairs of A followed by B alternated the order of memory on
and off. Each command included baseline, both proposals, restoration
between attempts and final verification. The compiled CLI took a median
5,221 ms with memory and 5,233 ms without. Median JSON stdout grew
from 1,465 to 1,663 bytes and from 442 to 504 tokens using o200k_base.
The difference in time was small relative to the spread of these runs.
These results use local scripted edits, exclude model costs and measure
a tie-break on a single public app.

### Title emphasis in Notive

We tested Notive's stock note rows and controlled sidebar variants on
the Pixel 10a emulator. The stock rows triggered neither `rowAlignment`
nor `weakHierarchy`. With equal leading icons, a title 64 dp from the
start stood out against five titles inset 56 dp. The audit also flagged
six subtitles at 18 dp and weight 600 paired with titles at 14 dp and
weight 400, all in the same color. Changing only the subtitle color
cleared the hierarchy hint while preserving the inset hint. A final
variant with consistent insets, stronger titles and smaller subtitles
cleared both. We restored the original sidebar and checked its bytes.

These checks describe rendered layout. They cannot decide whether a
secondary line is intentionally prominent or certify overall design quality.
