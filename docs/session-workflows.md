# FlutterPilot agent sessions

Use one writer per running app. Let other agents inspect, review and prepare
changes in parallel. Before the first edit, pick an existing screen to match,
define observable outcomes and identify one failure case. Keep the user’s
acceptance criteria in the project or task notes.

## Connect

These features are in this checkout. Build the CLI and server from the same
revision, initialize the app with the local SDK and restart its build.
Protocol 4 is needed for field-scoped checks, visibility modes, comma-safe
waits, guarded references and SDK stage timings. Existing installations
need rebuilding. Check `get_app_summary(setup: true)` and `fp doctor`.

An MCP client can keep a normal stdio connection. For shell agents, run
these in the target app folder with a running Flutter app. Use the checkout
path with `--local` or pass the compiled executable with `--server`.

```sh
fp session start --local /path/to/FlutterPilot --trace
fp session status --json
fp session call get_app_summary
fp session start --local /path/to/FlutterPilot --observer --name reviewer
fp session call get_errors --name reviewer --json
fp session stop --name reviewer
fp session stop
```

Each project and name gets a local worker. It keeps one MCP server warm
and serializes commands. `--uri` selects a specific VM. `-p` selects an app
folder. Pass the same name and project on later calls. Use `-` for JSON
on stdin. `fp session call` accepts an argument object, `plan` accepts a
steps array or a chain object, and `fixture` accepts a set of cases.

The worker uses a loopback connection and a random credential in the
user’s FlutterPilot home. Keep that directory private. Store no session
endpoint in git. Responses over 4,096 characters and images can produce
local artifacts. Use `fp session --json artifact -- ID` to get the path even for older IDs starting with a dash. Treat
screenshots and transcripts as app data. They stay on disk after stop.
An observer can read sensitive information and retains the same local
user privileges.

### Pick the integration

Keep direct MCP for a stream of small reads. In a Windows debug trial,
26 warm summaries took a median 4.49 ms (p95 5.85) via direct stdio and
20.97 ms (p95 24.32) with a fresh CLI process against the warm worker.
Six one-shot server processes including initialization, summary and exit
took a median 154.54 ms. One CLI start plus its first summary took 207 ms.
These are local observations, excluding agent inference.

The server handles legacy resource subscriptions and the 2026-07-28
`subscriptions/listen` stream, including filters and cancellation.
The development bridge negotiates 2025-11-25. The separate protocol tests
exercise the modern stream. There are still 67 registered tools. The
model-facing tool list measured 41,631 characters for all tools, 30,432
with the SDK and no plugins and 8,991 for zero-code inspection.

## Build from the app’s design

1. Start at `get_app_summary`. Pick a rendered control in a neighboring
   feature with the same purpose, state and visual hierarchy.
2. Call `inspect_widget(key: "LENGTH.meters", reference: true)`. This
   combines measured style with source locations, constructor arguments
   and nearby theme, state, variant and width candidates. Follow the
   example back to its declaration and verify the active branch before
   reusing it. The scan is bounded to local Dart files under `lib`.
   Hints use source spans and name matching. They can be incomplete,
   especially with generated code, duplicate names or no debug locations.
3. Check spacing, text hierarchy and tap targets against that screen.
   Capture the rendered result as well as asserting behavior. A clean
   accessibility audit alone says little about visual fit.
4. Run `audit_screen_health(breakpoints: {keys: ["LENGTH.meters"], height: 681})`.
   On desktop, this tests one dp below, at and above up to four inferred
   thresholds. It uses the first key’s measured viewport inset for named
   column thresholds. Start wide enough to show a fixed drawer. Use
   `breakpoints: {widths: [700, 1000], inset: 304, keys: ["LENGTH.meters"]}`
   to override inference. Explicit widths all receive that inset. Use a
   separate zero-inset run for outer layout thresholds. Read the requested
   and actual dimensions, key bounds and incomplete flags. Failed resizes
   and missing keys are gaps. Restoration is attempted on exit.
5. Use the [fixture runner](fixtures/README.md) for error, retry, empty,
   delayed or reordered responses and stress settings. Start from a
   disposable clean baseline. Cleanup restores documented defaults.
   Verify platform-specific behavior on a real target. A simulated inset
   and a scale factor do not reproduce every native keyboard or Android
   nonlinear accessibility setting.

On [ConverterNOW](public-app-trials.md) the reference found `UnitWidget`
at `lib/utils/utils_widgets.dart:9` and its call at
`lib/pages/conversion_page.dart:164`. A 1264 dp window contained a 960 dp
viewport. The automatic sweep measured the first field shrinking from 620
to 317 dp at 650 → 651, 669 to 320 at 1003 → 1004, and 469.5 to 303.3
at 1303 → 1304. The drawer breakpoint and grid breakpoints used different
coordinate spaces.

## Spend fewer turns on actions

- Use `get_interactive_elements(since: "start", compact: true)` once,
  then pass back its cursor as `since`. Apply changed indices and truncate
  to `count`. A stale cursor, different route or different projection gets
  a fresh list. A revision holds at most 250 controls and 128 Ki characters.
  For larger screens, query the specific controls you need.
- For an index in `refIndices`, use `tap_widget(ref: "cursor:index")`
  with the returned cursor. References are short-lived. The app rechecks
  route, key, row and hittability. Refresh on refusal. After two identical
  missing or disabled target failures, a third matching tap on an unchanged
  screen pauses for inspection. Refresh the control list, change the target
  or wait for the UI. The guard expires after 30 seconds.
- Use `wait_for` and `assert_widget` with `visibility` set to `present`,
  `visible` or `actionable`. For editable fields, use a key with text
  and `exact: true` so the same value anywhere else cannot pass.
- Use `execute_action_chain` for known steps. Add `rows` for repeated
  field edits and checks. [This working plan](fixtures/conversions-plan.json)
  converts meters to kilometers. Run it on the English Length page.

```sh
fp session plan /path/to/FlutterPilot/docs/fixtures/conversions-plan.json --json
fp session fixture /path/to/FlutterPilot/docs/fixtures/converter.json --json
```

Row values are strings substituted only for whole `{{column}}` text
arguments. Use fixed keys, `enter_text` and `assert_widget`. End each
row with an assertion. All input is validated before dispatch. The limits
are 100 rows, 12 steps per row, 512 total steps and 256 KiB of expanded
actions. Native calls contain at most 16 steps and keep rows together.
A failure stops the sequence. The report under `flutterpilot/reports`
contains step numbers and outcomes, without field values. `review: true`
requests design review on success and a small screenshot for an observed
step failure when capture is available. A missing reply means inspect the
current app before deciding what to do next.

### Measured on Windows

The [reproduction script](../packages/fp_server/tool/benchmarks/conversion_matrix.py)
runs one plan, two trials of individual calls and one more plan. It
checks the final field independently and deliberately fails row four. We ran the script twice on a Windows debug build using a
warm direct MCP connection. Each trial made 50 edits and 50 exact
kilometer-field checks. Medians below include all four trials per method.

| Per 50 conversions | One chain per edit | One plan |
|---|---:|---:|
| MCP calls for the edits and checks | 50 | 1 |
| Elapsed time | 3.636 s | 2.248 s |
| Text response tokens | 6,075 | 38 |
| Complete result tokens including structured output | 14,525 | 153 |

The measurement excludes setup, the independent final read, input tokens,
model inference and the intentional failure. Tokens use the o200k_base encoding.
Report paths affect counts. The four per-edit totals were 3651.5, 3621.2,
3552.3 and 3934.6 ms. The plans took 2672.0, 2257.0, 2212.8 and 2238.6 ms.
The first implementation repeated focus work in larger
batches and measured 3.38–3.95 s against 3.24–3.47 s in the same test.
The revised path skips redundant focus acquisition for verified pairs on
an already focused, visible, stable field. It preserves both post-edit
frames. Do not generalize these numbers to navigation or network waits.

## Coordinate and resume

Start `verify_feature(feature: ..., criteria: [...])` and select a
criterion. Drive the app and perform an explicit check. Mark an adverse
case with its own criterion. Closing a criterion gathers evidence. Use
`verify_feature(finish: true)` to write the final report.

- Inspect ownership with `list_connected_devices(writer: "status")`.
  The first writer acquires the app lock. Hand off with `writer: "release"`
  and then `writer: "acquire"` in the new process. Writers share a host and
  temporary directory. Idle leases expire after two minutes. A fleet
  rejects duplicate app identities and checks reachable leases up front.
  Native writer identity uses the VM service isolate when it is available.
  This keeps forwarded connections together even when the start timestamp
  fluctuates slightly. Older peers fall back to process and start time, then
  endpoint identity. Before upgrading, finish any active verification and
  restart all writer sessions together. Older builds can use different lock
  and checkpoint keys for the same VM.
- Resume with `verify_feature(resume: true)` against the same running VM.
  Match numeric positions to your original criteria. The versioned checkpoint
  in `.dart_tool/flutterpilot` retains closed verdicts and at most 128 recent
  receipt statuses. Labels and raw evidence stay out of the journal. Recheck
  the open criterion. A restarted VM needs a new verification.
- A cancelled or expired queued call must not dispatch later. An already
  dispatched write can have an unknown outcome. During verification inspect
  the app, then use `verify_feature(resolve: "ID", outcome: "applied")` or
  `"not_applied"` as the evidence warrants. No write is automatically
  replayed. Outside verification, inspect uncertain state manually.
- On an Android 11 emulator, the MCP writer accepted criterion one and
  released the app. The CLI resumed, preserved the first pass, rechecked
  criterion two and finished 2/2. A stale write from the original process
  was refused. The keyboard also reduced the control list from 12 to 7,
  invalidating the earlier reference. On the final SDK build, a separate
  50-row plan passed in 6.44 seconds on the Android 11 emulator. We read
  the final 2.5 independently. An incorrect expectation stopped row three
  with 4500 still in the input field. The Windows benchmarks above give
  the paired comparison.

## Measure before tuning

Use `--trace` at server or session startup and run `fp stats --json`
from the project. Compare p50/p95 by platform and tool. Stage totals
include queue, VM round trip, lookup, dispatch, settle, quiet watch, diff,
capture and encode when available. Stages overlap. Also check text bytes,
repeated selector failures and time from the first call to the first
closed passing criterion. `--no-call-log` disables the call log. Trace data
does not include arguments, screen contents or result text.

For app performance, profile on a representative device. The profiler
counts UI overruns, raster overruns and the union separately from high
end-to-end latency. It does not derive delivered FPS from average latency.

The SDK includes optional [package skills](../packages/fp_sdk/skills)
for feature review, layout diagnosis and session recovery. The source
lives in the server guidance directory. The package dry run, skill lint
and temporary consumer install were verified locally.

### Reproducing the checks

On a Windows host with limited memory, run static analysis, the package
suite and the Windows integration test sequentially. Shut down test
emulators when no longer needed. Under concurrent load on our host, a
Windows debug process ran out of memory during the long-list flow and
separate MCP initialization probes exceeded their 30-second limit.
Check process logs before classifying these as app failures. Keep the
normal budgets when rerunning.

```sh
dart analyze
dart run tool/package_test_runner.dart
cd packages/fp_server
dart run tool/e2e_test.dart -d windows
```

The [research backlog](agent-sessions.md) also proposes a blinded
multi-agent evaluation of first-handoff quality. These engineering
benchmarks measure interaction and verification. They cannot establish
that any model will produce a polished app on its first attempt.
