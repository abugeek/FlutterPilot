# FlutterPilot on four public Windows apps

On 2026-12-22 FlutterPilot drove four independent Flutter applications through
[fp_bridge.dart](../packages/fp_server/tool/fp_bridge.dart). Two runs of 30
edits each in both ConverterNOW and Open Dev passed all **120** exact output
checks after an SDK fix. The tests also caught a misdirected tap in Streak and
an incompatible dependency added by `fp init`. All three have regression tests.

These are targeted Windows debug runs. They exercise FlutterPilot, existing
screens and local persistence. They don't measure agent reasoning, one-shot
app generation, physical device performance or release frame budgets.

For mobile results, see the [Android trials](android-field-trials.md) on two emulators.

## What was exercised

| App and pinned checkout | Test and independent evidence |
|---|---|
| [ConverterNOW 4.7.1](https://github.com/ferraridamiano/ConverterNOW/tree/0b5da2bea1756beab13eb5c852307cac3f8b15ab) | Entered 1500 meters and checked 1.5 kilometers in the screenshot, named field properties and exact text. Switched via the drawer and checked 100 °C gave 212 °F and 373.15 K. Audited length, temperature, settings and about through go_router. All four routes were visited and the original location was restored. |
| [Streak 2.13.0](https://github.com/InlitX/streak/tree/77ce29413bf8b9d0d65eb83ffd08acb8d642fa01) | Skipped onboarding, created and completed “Read ten pages”, checked its Hive completion after restart, then created two to-dos. The first had a multiline note. Verified the completed group and both saved `done` flags after launching a new process. |
| [Open Dev 1.0.0](https://github.com/Jamalianpour/open-dev/tree/ac2305c68ed1990fc714a1a11e2f325dfc9ed2e6) | Filtered the toolbox, opened Color Picker, checked the recent tool in SharedPreferences, set `FF336699` and verified `rgb(51, 102, 153)` on the screen and via assertions. Switched themes in both directions. |
| [Notive 1.0.0](https://github.com/crindalwalt/project_notive/tree/8423e8d7c877bbca374ff9f0a36dc65b3859f95f) | Reproduced a caught SQLite startup failure, repaired the schema in the test checkout, created and saved “Apollo draft”, opened it after restart, created “Research” in a folder dialog and filtered the list. Queried the notes and folders tables again after a fresh launch. |

### Three FlutterPilot failures and their regression checks

1. **Setup could break dependency resolution.** With Open Dev's `go_router: ^13.2.1`,
   `fp_gorouter` requires `>=14.8.0 <19.0.0`. The original automatic addition
   failed `flutter pub get`. On a second clean checkout, the revised `init`
   skipped this optional plugin, retained Dio and SharedPreferences, and pub
   resolved `go_router 13.2.5`. `doctor` explained the constraint. The guard
   checks direct declared ranges against plugin manifests. Transitive conflicts,
   overrides and custom sources still need pub resolution.
2. **Visible results were missed.** The old text assertion only looked at
   `Text` and `RichText`. The converter uses editable fields and the color tool
   uses selectable text. Single, batched and chained checks now read visible
   non-obscured `EditableText` values. Old outputs failed the exact check after
   another edit. Unit tests also cover hidden tabs, obscured values and key-only
   matches. Use `get_widget_properties(key: ...)` when two controls can show the
   same value. Assert a derived result, since the entered input can match itself.
3. **A checkbox tap opened the editor.** Streak exposed a custom 26 × 26 checkbox
   in a 218 × 106 tappable card. The surrounding card matched the checkbox label,
   and the original toggle reported success even though Hive retained `done: false`.
   An exact checked/toggled semantics label now beats the wrapper. The SDK resolves
   one actual control, checks its tap point and skips a tap when the value is
   already correct. Both real tasks moved to completed. One immediate Hive read
   still saw the previous state during an asynchronous save. Check persistence
   separately. The group label `COMPLETED 2` combines two text widgets, so use
   `assert_widget(key: "COMPLETED 2")` or check each text separately.

## Responsive audits

With each workflow populated, ran `audit_screen_health` with `designQuality` and
`preview` enabled at 390 × 640, 768 × 660 and 1180 × 650 logical pixels. Then set
`textScale: 2` on the restored window, audited again and returned to scale 1.
All four matrices reported restoration. **10 of 12 requested sizes were reached.**

| Screen | Viewport findings | Double text at original size |
|---|---|---|
| ConverterNOW length | No overflow in three sizes | No overflow at 1264 × 681 |
| Streak Today | One clipped-element warning and contrast warnings | A 120 × 6 gesture area flagged at 1298 × 712 |
| Open Dev Color Picker | Two partial results. The first widths were both clamped to 1084. Only 1180 × 650 matched. | 183 px bottom overflow at 1234 × 661 in [color_view.dart](https://github.com/Jamalianpour/open-dev/blob/ac2305c68ed1990fc714a1a11e2f325dfc9ed2e6/lib/views/color_view.dart#L135) |
| Notive editor | Two right overflows at 390 × 640, 79 and 154.8 px in [word_style_editor.dart](https://github.com/crindalwalt/project_notive/blob/8423e8d7c877bbca374ff9f0a36dc65b3859f95f/lib/widgets/common/word_style_editor.dart#L246) lines 246 and 848 | No overflow at 1264 × 681. Four label and eight contrast warnings |

The Notive and Open Dev previews showed overflow stripes. Treat spacing,
palette, clipping, hit-area and contrast warnings as review leads. For example,
Open Dev exposed seven selectable values as small targets on its color screen.
Counting each at every width would inflate the number of distinct issues.

## Measurements

Windows x64, Ryzen 7 9800X3D, Flutter 3.50.0 (`ab2912035e`), Dart 3.14.0,
debug apps, locally compiled AOT MCP server and one dedicated loopback bridge
per app. The final run used fresh app processes. The Windows integration suite
was also running on the host, so timings are indicative. Each screen had one
warm-up and 30 measured rounds of seven calls, **840 measured calls** total.
The bridge records integer milliseconds around the MCP request. Each timing
below is median / nearest-rank p95 in ms.

| Screen and exact assertion | Summary | Text check | Controls | Compact | Unchanged | Design audit |
|---|---:|---:|---:|---:|---:|---:|
| ConverterNOW 1264 × 681, `1.5` | 6 / 12 | 1 / 3 | 4 / 6 | 4 / 7 | 4 / 10 | 17 / 22 |
| Streak 1484 × 881, `Read ten pages` | 8.5 / 12 | 2 / 2 | 3.5 / 8 | 3 / 5 | 3 / 4 | 17 / 25 |
| Open Dev 1234 × 661, `rgb(51, 102, 153)` | 6 / 10 | 2 / 2 | 4.5 / 6 | 4 / 7 | 4 / 7 | 13 / 23 |
| Notive 1264 × 681, `Apollo draft` | 5 / 10 | 1 / 2 | 3.5 / 6 | 3.5 / 6 | 3 / 6 | 14.5 / 28 |

Median response text tokens using `tiktoken 0.14.0` and the o200k_base encoding exclude
images, request arguments, headers, duplicated structured content and model
reasoning. The unchanged column uses the second consecutive compact diff read.
The first seeds the comparison and is included in the round count.

| App | Summary | Text check | Controls | Compact | Unchanged | Design audit |
|---|---:|---:|---:|---:|---:|---:|
| ConverterNOW | 549 | 11 | 864 | 388 | 10 | 743 |
| Streak | 386 | 11 | 684 | 301 | 10 | 1608 |
| Open Dev | 221 | 18 | 1199 | 327 | 10 | 1198 |
| Notive | 353 | 10 | 964 | 271 | 10 | 2329 |

Compact lists saved 55–73% on first reads by omitting bounds and source.
The 68–120× difference applies only to repeating a controls list that hasn't
changed. Skip redundant reads if the preceding action already answered the
question. Timings for actual changes were much higher.

| Two-step action chain | Run 1 ms | Fresh launch ms | Passed |
|---|---:|---:|---:|
| Change Celsius, assert Fahrenheit | 408 / 467 | 367.5 / 391 | 60/60 |
| Change hex, assert RGB | 96 / 120 | 59 / 69 | 60/60 |

Each run cycled three pairs ten times. Run 1 followed a hot restart for the
assertion fix. The fresh launch also included the checkbox fix. These are
repeatability checks on the same machine. No causal speedup is inferred.

## Reproduce locally

Use disposable checkouts of the linked revisions and synthetic data. Run
`fp init --local <FlutterPilot checkout>` and `flutter pub get` in each.
For isolation, change the Windows runner's CompanyName in each test copy
and use fresh data directories. No app sources, credentials or generated
screenshots are included here.

- **ConverterNOW** — Bootstrap the workspace. If the Melos post-hook cannot
  find `melos`, run the translation, vector icon and exchange-rate generators
  in its pubspec individually. The exchange-rate fetch failed TLS verification
  here, so generation used the bundled rates. Currency conversion was excluded.
  Add `RiverpodPilotObserver` to `ProviderScope`, register the app router and
  SharedPreferences.
- **Streak** — Add the explicit Cupertino import for
  `CupertinoPageTransitionsBuilder` in `lib/core/routing/app_navigator.dart`
  for this Flutter revision. Use a temporary Windows app data directory.
  Disable notifications, autostart and placement persistence in the lab.
  Add `NavigationTracker` and register the habits, todos, categories and notes
  boxes with `HivePilotInspector`.
- **Open Dev** — Keep the original router dependency. For Flutter 3.50, use
  a local copy of `re_editor 0.8.0` with `bool onFocusReceived() => false;`
  on `_CodeInputController`, matching the framework default. Point the test
  app's dependency override at that copy. Register SharedPreferences and Dio.
  The clean dependency-resolution check ran without this build workaround.
- **Notive** — Use a temporary database path. Add `NavigationTracker` and
  register the opened database with `SqflitePilotInspector`. Before the
  repair, restart after connecting and query `get_debug_logs(query: "no column")`.
  The default folder insert included `emoji` and `color`, missing from the
  [table definition](https://github.com/crindalwalt/project_notive/blob/8423e8d7c877bbca374ff9f0a36dc65b3859f95f/lib/data/database/database_helper.dart).
  Even the in-memory fallback failed. The app caught the exception, leaving
  the uncaught error count at zero. For the workflow use a fresh lab database
  with `emoji TEXT` and `color INTEGER` added to the folders table.

Launch each app with `flutter run -d windows --vmservice-out-file=.dart_tool/flutterpilot_vm_uri`.
Follow the [bridge instructions](../packages/fp_server/tool/benchmarks/README.md).
Start with `get_app_summary(setup: true)`. Recreate the screen and exact value
from the table, then run from `packages/fp_server` with the appropriate port.

```sh
python tool/benchmarks/runtime_benchmark.py --port 8765 --field-text "1.5" --tokens --trials 30
```

For the edit loops, send `execute_action_chain` with `enter_text` followed by
`assert_widget(text: expected, exact: true)`. Require both steps to pass.

- ConverterNOW uses `TEMPERATURE.celsius` with pairs `0 → 32`, `20 → 68` and
  `100 → 212` on `/conversions/temperature`.
- Open Dev uses `Value` on Color Picker with `FF112233 → rgb(17, 34, 51)`,
  `FFABCDEF → rgb(171, 205, 239)` and `FF336699 → rgb(51, 102, 153)`.

Use `exec_sql_query()` to inspect tables before reading the Notive rows,
and `get_hive_contents(box: "todos")` for the Streak completion flags.
