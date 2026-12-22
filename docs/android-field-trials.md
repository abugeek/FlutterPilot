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
