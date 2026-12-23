# FlutterPilot performance on Windows

On the example's 29-control Todos screen, a warm summary took **5 ms**
and an unchanged full-size screenshot comparison took **24 ms**. The
largest saving was in response length. A repeat read of the same controls
can return **10 tokens** after a full read of 1,425 tokens.

## Live MCP results

Measured on 2026-12-22 against Git revision `75ec23e`. Two instances of
the [example](../examples/flutter_pilot_example) ran on Windows x64
with Flutter 3.50.0 and Dart 3.14.0. Both used the same screen, 15 todos,
1264 × 681 logical pixels and a device pixel ratio of 1. Each had a
separate Windows runner, SDK, compiled AOT server and bridge. The app ran
in debug mode, as it does during a typical editing session.

The [benchmark runner](../packages/fp_server/tool/benchmarks/runtime_benchmark.py)
alternated which build went first for 50 measured rounds after one warm-up.
Times are median / p95 milliseconds from the bridge's MCP request through
the reply. They exclude Python, HTTP to the bridge and model latency.

| Operation | Before, ms | After, ms | Text tokens after |
|---|---:|---:|---:|
| App summary | 28 / 32 | **5 / 6** | 446 |
| Screen health | 11 / 15 | **9 / 11** | 257 |
| Visual comparison, identical, scale 1 | 133.5 / 165 | **24 / 28** | 20 |
| Visual comparison, identical, scale 0.5 | 38 / 50 | **8.5 / 10** | 20 |
| Interactive elements | 3 / 5 | 3 / 4 | 1,425 |
| Interactive elements, compact | — | 3 / 4 | 571 |
| Interactive elements, unchanged repeat | — | 3 / 4 | 10 |
| Widget tree | 3 / 4 | 3 / 3 | 655 |
| Unchanged tree diff | 2.5 / 3 | 3 / 4 | 48 |
| Assert visible key | 1 / 2 | 2 / 3 | 11 |
| Recent errors | 1 / 3 | 1 / 2 | 5 |

Assertion and tree-diff medians rose by 1 and 0.5 ms. These differences
are near the integer clock resolution. In separate 30-round runs, the
summary ranged from 3 to 6 ms on the new server. Use the paired run for
comparisons. The numbers describe this workstation and screen only.
[Flutter recommends profiling on physical devices](https://docs.flutter.dev/perf/ui-performance)
for app rendering and release performance.

### What changed

- A successful SDK snapshot identifies the live isolate, so the server can
  reuse its entry point and start times. Disk and reload state are checked
  every time. Editing `lib/screens.dart` in the test app produced a warning
  on two consecutive reads. Hot reload cleared it.
- The SDK shares one list of controls during a synchronous snapshot across
  the summary, clipping check and tap target audit. It rebuilds the list on
  the next call. On a separate 200-card widget test, the median of 15
  snapshots fell from 30.99 to 12.16 ms. Run
  `flutter test test/inspector_cost_benchmark_test.dart` in `packages/fp_sdk`.
- A visual check still captures a fresh frame. Identical bytes bypass the
  pixel scan once the baseline has decoded successfully. Different bytes
  take the pixel path, which compares packed RGBA values and checks masks
  only for changed pixels. The server can keep one decoded named baseline
  in the unused part of its 32 MiB baseline budget. A save clears it.
  The previous frame belongs to one device.

For a changed image, save a baseline on All with
`compare_screenshot(name: "pair", save: true, scale: 1)`.
Tap Done, wait for animations and call `assert_widget(key: "todo_4")`.
Then repeat `compare_screenshot(name: "pair", scale: 1, threshold: 5)`.
Over 30 alternating trials after warm-up, median / p95 fell from
**127.5 / 163 to 74 / 89 ms**. Both builds counted 26,802 changed pixels
(3.11%) in a 718 × 605 region starting at (27, 64). Setting the threshold to
zero correctly failed on both and produced byte-identical highlighted PNGs.
The timings above exclude producing that failure image.

## Token costs and usage

Counts use [tiktoken](https://github.com/openai/tiktoken) 0.14.0 with
`tiktoken.get_encoding("o200k_base")`. They measure tool text alone. Images, request arguments, model
reasoning, wrappers and duplicate structured fields are excluded. Clients
choose which fields to show a model, so billed usage varies.

| Request | Text tokens | When to use |
|---|---:|---|
| Original controls list | 1,451 | Reference at `75ec23e` |
| Default controls list | 1,425 | Include geometry and source |
| `get_interactive_elements(compact: true)` | 571 | Identify controls and their states |
| Same options with `diff: true` and no changes | 10 | Recheck a list already in context |
| `assert_widget(key: "todo_3")` | 11 | Check one known target |

The **145×** ratio compares the old full response with one unchanged
repeat. It applies only to that response. For ten identical reads, the
first compact response and nine unchanged repeats cost 661 tokens, versus
14,510 for ten old full responses, about 22× less text. Skip unnecessary
reads altogether when an action already reports its outcome.

Filters run before grouping. `types` uses exact type names ignoring case,
and `query` matches a substring. An identical repeat compares all matched
rows in order, including collapsed rows, state, bounds and source. A changed
filter, changed result or missing previous read returns the list again.
Use `collapse: false` to inspect every row. Only one prior snapshot of up to
128 Ki UTF-16 code units is kept per device. Larger lists always return in full
subject to the requested grouping.

The example exposed 50 tools in both builds. Serializing their names,
descriptions and input schemas as a compact JSON array took **7,656 → 7,575**
tokens. Projecting the same catalog onto the existing `--tools core` set
gave 27 tools and **4,502 → 4,450** tokens. Core omits
`get_interactive_elements` and `compare_screenshot`. Use the default profile
for the workflows above. The complete 67-tool catalog shrank from 42,493 to
42,094 UTF-8 bytes in `tool/tool_list_report.dart`'s per-tool measure.

## Startup and reproduction

The [startup harness](../packages/fp_server/tool/benchmarks/README.md)
measured AOT process spawn through `tools/list` separately. With no app,
the original executable measured 64 ms initially and 26 ms on a repeat.
The candidate measured 27 ms. A closed local endpoint measured 22 ms on
both repeat runs. All 21 trials per case succeeded. This variation gives
no evidence of a startup speedup. A separate six-trial connected check
using the same live app for both servers reached its first summary in
142 ms before and 132 ms after, including process startup.

Follow the [bridge instructions](../packages/fp_server/tool/benchmarks/README.md)
to reproduce the live run. For the Windows fixture, run these commands
from the repository root with an unused scratch directory.

```powershell
flutter create --no-pub --platforms windows --project-name flutter_pilot_example .dart_tool/bench_app
Copy-Item examples/flutter_pilot_example/pubspec.yaml .dart_tool/bench_app
Copy-Item examples/flutter_pilot_example/lib/* .dart_tool/bench_app/lib -Recurse -Force
Set-Location .dart_tool/bench_app
flutter pub get
flutter run -d windows --vmservice-out-file=.dart_tool/flutterpilot_vm_uri
```

Repeat in the baseline checkout. Wait for the Todos list to load and use
the same viewport and data in both. A failed call or a changing screen
invalidates the run.

## Design references and next experiments

The [official Dart and Flutter MCP server](https://docs.flutter.dev/ai/tools)
provides SDK diagnostics and runtime inspection.
[Marionette](https://github.com/leancodepl/marionette_mcp) also drives
Flutter widgets at runtime. These comparisons informed the choice to measure
repeat inspection and verification. No competing server was timed here.

The compact option follows [Anthropic's guidance on selectable response detail](https://www.anthropic.com/engineering/writing-tools-for-agents)
and [Playwright MCP's optional snapshot bounds](https://github.com/microsoft/playwright-mcp).
Existing structured verdicts remain available alongside text for
[MCP clients](https://modelcontextprotocol.io/specification/2025-11-25/server/tools).

Next, compare the same workflows on a physical Android device, track
end-to-end tokens and task success in clients with deferred tool loading,
and measure capture versus PNG decoding on high-DPI displays. Prioritize
the changed-image path and investigate the 1 ms assertion difference on a
finer clock before changing finder behavior.
