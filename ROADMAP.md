# FlutterPilot Roadmap

Handoff document for the next agent (or human). Read this, then `CLAUDE.md`.

**North star:** a *useful, working* tool, not a feature-rich one. Every tool must
be proven on a real app before it ships, return honest results (never "success"
when nothing happened), and cost the agent as few tokens as possible. Fewer
tools that always work beat many tools that sometimes work.

---

## Next (2026-12-30): help without being asked

Paired agent runs ([results](docs/agent-benchmark-results.md)) found no gain in
solved tasks on small apps and about twice the time. Use them to judge changes.

1. Finish check that looks at the changed screens by itself: tried twice and
   dropped (same results page). Verdicts were right, reaching the screen was
   not. Retry only with a way to deep screens proven on apps by other authors.
2. Cut the cost of a check the agent does ask for: launch, save, replays.
3. Repeat on a large app and a long session, where a widget test is costly.

## 0. State as of 2026-09-30

- 63 MCP tools (§4.2 merged families into one tool with a parameter; §4.7 merged the five
  gesture tools into `gesture_widget(gesture: ...)`); an app sees only the tools that work
  for it (a Dio-only app 43, zero-code 15). SDK + 12 plugins + server + CLI. All packages
  analyze clean and pass unit tests.
- `packages/fp_server/tool/e2e_test.dart` — the real gate: creates a
  fresh app, runs `flutterpilot init --local`, launches it with `flutter run`,
  drives it through the MCP server over stdio. 32/32 checks pass on macOS
  (also runs in CI on `macos-latest`).
- Evaluated and streamlined for pub.dev: agent evaluation scripts and third-party
  benchmark dependencies have been retired to keep FlutterPilot lean, self-contained,
  and zero-cost to run. Validation is performed through deterministic unit tests,
  protocol compliance suites, and the end-to-end integration harness.
- Field-test app: `../hn_reader` (sibling of this repo, its own git history):
  Hacker News reader with Riverpod 3, go_router 18, Dio (+ Algolia search),
  sqflite bookmarks, shared_preferences theme, connectivity banner, right-click
  context menu, Enter-to-search. Launch it with
  `flutter run -d macos --vmservice-out-file=.dart_tool/flutterpilot_vm_uri`.
- e2e passes on macOS, iOS simulator, Android emulator and web (Chrome);
  all four run in CI. See the [Windows public app trials](docs/public-app-trials.md)
  for four additional apps, their setup requirements and measurements.
- Plugins field-tested: riverpod, go_router, dio, sqflite, shared_preferences,
  connectivity (read-only) in `../hn_reader`; bloc, drift, hive_ce,
  secure_storage, supabase in `../notes_app`; firebase (Auth + Firestore,
  emulators) in `../firebase_app`; plain hive in `../hive_app`.
- MCP-curation lab apps (2026-10-14): `../fp_lab_shop` (Riverpod, go_router,
  Dio, sqflite, shared_preferences), `../fp_lab_notes` (Bloc, Drift, Hive CE,
  secure storage, connectivity), `../fp_lab_plain` (zero-code). Each is its own
  git repo; planted defects and the tool calls that find them are in its
  `LAB.md`.
- Responses that cut a list say what was cut and how to see the rest
  (2026-10-14, task 07): "Showing 100 of 342 matching log entries (newest
  kept). Narrow with level, query, sinceSeconds or logger, or raise limit
  (max 500)." One helper, `src/truncation.dart`; no line when the list is
  complete.
- Round-1 field-test fixes (2026-10-14, task 11): `simulate_network(offline)`
  now beats `mock_http_response` — a mock stands in for the server, offline
  means no request reaches one — and `slow_3g`/`fast_4g` delay a mocked answer
  too (`packages/plugins/fp_dio`). `get_debug_logs` merges what the
  app printed before the connection from the SDK's own buffer (deduped by
  time; a zero-code app is told it isn't available). `get_app_summary`'s
  uncaught errors carry the same "before the last reload" mark as
  `get_errors`, from one function (`src/error_freshness.dart`).
  `flutterpilot smoke` audits every screen at text scale 2 as well
  (`--no-text-scale`, report per pass). `TOOLS.generated.md` gained a
  freshness test, so a tool change can't leave it stale again.
- The core profile's tool limit is measured, not remembered (2026-10-14, task
  12): Cursor's MCP docs state no tool limit, VS Code's Copilot errors above
  128 tools per request, Claude Code states no fixed per-server cap, and the
  official Dart MCP server as `mcp install` writes it lists 4 (Dart 3.13.4).
  `--tools core` is 29 names (20 363 bytes) — 28 for `fp_lab_shop`, 25 for
  `fp_lab_notes` after plugin gating — so 29 + 4 + 5 fits with room and
  nothing was cut.
- Rounds 1–2 are one branch (2026-10-14, task 13): #125–#127 merged into #124
  (`--no-ff`), the findings file and this roadmap hand-merged, the missing
  `## Unreleased` entries written (server, CLI, Dio plugin), and the last two
  findings fixed — `smoke` reads the route table from the `Routes: ` line, not
  the `Path params:` map before it (#344), and the e2e waits for the app to
  exit and retries its scratch-folder delete on Windows (#340).
- A relaunch cannot leave the app down (2026-10-14, task 14):
  `launch_app(relaunch: true)` with no `device` now keeps the device the
  running app is on — the VM's platform names `windows`/`macos`/`linux` — and
  says so, instead of stopping the app and then letting `flutter run` fail with
  "More than one device connected" (#346, found in task 13's field check). When
  the device cannot be told it refuses *before* stopping anything, naming the
  ids from `flutter devices --machine` and the call to make; a fresh launch
  with one device and a project's own `launch.json` command are unchanged. One
  function decides that order (`prepareLaunch`, `src/app_launcher.dart`), and
  the unit tests inject the stop and device-list functions. A call that only
  waits for a launch already going on skips the device question entirely
  (`waitsForRunningLaunch`), so waiting still needs no `device`.
- Reproducible evidence gates (2026-10-16, `mcp-quality-next` task 00):
  `melos run test` now calls `tool/package_test_runner.dart`, a fail-closed
  portable runner (selects Dart vs Flutter per package, hard-errors on a missing
  toolchain or an un-bootstrapped package, never downgrades a failed Flutter run
  to Dart; 16 regression tests). Size reporting is split into characters (the
  legacy budget unit, unchanged), UTF-8 bytes, wire bytes and estimated tokens
  (`lib/src/tool_list_bytes.dart`, `tool/tool_list_report.dart`).
- Truthful effects and retry safety (2026-10-16, task 01): one reviewed policy
  module (`lib/src/effect_policy.dart`) decides, per service-extension call,
  whether it is mutating and whether it is replay-safe after a lost response. An
  unlisted extension defaults to mutating and never replayed; the old
  `_isReadOnlyExtension` prefix heuristic is gone. `audit_screen_health`,
  `get_state`, `get_debug_logs` and `get_http_profile` now advertise `acts` (they
  can clear FlutterPilot's own capture) while still observing as reads for
  scheduling/replay. The `openWorldTools` trust boundary is widened to the app's
  reach.
- Nested contracts and all-step preflight (2026-10-16, task 02): every composite
  (`execute_action_chain`, `run_on_devices`, `get_memory_details(cycle:)`,
  `profile_action`) validates all steps through one shared preflight
  (`preflightStep`/`preflightChain`, `lib/src/action_chain.dart`) before any step
  runs — shape, retired-name translation, allowed family, availability, profile,
  and the tool's own argument gate (the same `_toolArgGates` a direct call uses).
  A compact shared step envelope (`{"tool", "arguments"}`) is used by all three
  list composites, and refusals name the path (`steps[2].arguments.key`). No
  budget number changed (`all` 40,737 / `sdk_no_plugins` 28,981 / `zero_code`
  9,698, all within their existing ceilings).
- Task-00 correction (2026-10-16, found in task 01): the shared
  `toolModelProjection` stripped only `annotations`, but the running server's
  `tools/list` also sends an `execution` key, so the doc generator over-counted
  (43,221) against the freshness test (40,701) for the same 63 tools. The
  projection now returns exactly `{name, description, inputSchema}`.
- Official Inspector interoperability (2026-10-16, task 03): `tool/inspector/`
  pins `@modelcontextprotocol/inspector` **2.11.0** (Node engine ≥ 22.19.0) with
  a committed lockfile and a portable wrapper (`inspector_cli.dart`) that runs
  the pinned CLI against the server over stdio — one process per probe, a
  read-only temp `--config`, an isolated secret store, `protocolEra: legacy`,
  a bounded per-probe deadline with a process-tree kill, an output cap, and
  single-envelope stdout parsing. Ten read-only probes plus a negative refusal
  and a recovery probe; a real run on Windows negotiated `2025-11-25`, passed
  `tools/list --strict` with `0 errors, 3 warnings across 2 tools` (the bare
  `ArgAny` schemas), and refused a missing-`steps` call with exit 5 `isError`
  naming `steps`. The raw suite now fails closed on stdout hygiene
  (`test/support/stdout_hygiene.dart` + a redacted `BoundedStderr`), and a new
  `official-mcp-inspector` CI job runs the wrapper on Linux and Windows. Node is
  needed only for this check; the Dart server never needs it.
- Startup / MCP-readiness benchmark (2026-10-16, task 09):
  `tool/benchmarks/startup_benchmark.dart` measures what a user waits for on one
  monotonic clock (spawn → `initialize` → `tools/list` → first read → connected
  read) across `no-app`, `unavailable` and `connected` states and across `dart
  run` vs the exact AOT executable, interleaving builds over 20 warm trials with
  the first trial reported separately. Results are versioned, metadata-only JSON
  under a git-ignored `benchmark-results/`. Measured on Windows (revision
  `3c9e322`, Dart 3.13.4, Flutter 3.47.5): no-app MCP-ready **780 ms** on AOT vs
  **2929 ms** on source (AOT removes ~2.15 s / ~73%), but an unreachable VM
  endpoint adds **~2.1 s in both builds** (+71%), because `start()` still awaits
  `_connectToVmService()` before the stdio transport. The honest reading:
  AOT is the big win and already ships; the blocking connection is the remaining
  bottleneck, so a startup-order change is **recommended for separate approval,
  not made here**. The connected case and the Linux CI job are not run on this
  workstation.

- Analyzer-fallback investigation (2026-10-16, task 10): the reload-error
  fallback (log-first, then a bounded one-shot `dart analyze
  --format=machine` on the files edited since the last good reload) was
  isolated into a testable `analyzerFallbackErrors(...)` with an injectable
  runner, and given **opt-in** metadata counters (`CompileFallbackEvent` /
  `compileFallbackObserver`, null by default — counts and outcomes only, no
  paths or messages). Measured on a disposable package (Dart 3.13.4, 15
  trials): the scan and log extraction are ~0 ms; one-shot `dart analyze` is
  ~1.8–1.9 s and does **not** warm (only ~4% / 72 ms cold→warm). The installed
  companion **`dart mcp-server`** v1.2.0 already exposes **`analyze_files`**
  ("analyzes specific paths, or the entire project, for errors"),
  **`lsp`** and **`get_runtime_errors`** (verified via `tools/list`, not
  assumed). Decision: **no daemon** — retain the log-first one-shot fallback and
  improve guidance; the reuse gate is not claimed and incidence was not
  measurable without a running app. `tool/benchmarks/analyzer_fallback.dart` and
  `companion_capabilities.dart` record the evidence.
- Retired experimental eval runner: the experimental LLM agent-eval runner in
  `tool/eval/` was retired in favor of zero-dependency deterministic testing.
  MCP protocol compliance, effect policies, schema contracts, and official Inspector
  gates provide repeatable verification without paid API keys or network flakiness.
- Focused, coherent, bounded resource reads (2026-10-16, task 06): each fixed
  resource now names the app extensions it reads (`_resourceExtensions` in
  `lib/src/resources.dart`) instead of the old gather-everything
  `_liveResourceData()`, which always read the snapshot, the errors **and** the
  widget tree for every URI. `flutterpilot://devices` makes **zero** app calls;
  the summary reads the snapshot and errors but never builds a widget tree; and
  the errors, tree and logs read one thing each, so a slow or failing tree can
  no longer delay, fail or grow them. A `ResourceAppConnection` seam (with a
  test-only `resourceAppConnectionForTest`) records per-URI call counts and
  injects a missing extension, a failure, a device switch or a reconnect. Each
  read pins the active device + connection generation and re-checks after every
  await, reporting `contextChanged` rather than blending two apps; an error list
  that was asked for and did not arrive is reported `errorsUnavailable: true`,
  never as a clean zero. Output is redacted structurally (so JSON stays valid)
  and bounded by items (`truncationNote` metadata) with a 512 KiB byte cap on
  the text resources; template URIs percent-encode keys/routes (spaces, slashes,
  quotes, Unicode) while the app is asked for the raw value. Measured against a
  large fixture (120 errors, 1,500-node tree): summary 210 B / 2 calls, errors
  9,473 B / 1, tree 112,313 B / 1, logs 558 B / 1, devices 77 B / 0 — **five
  calls for a full five-resource sweep, tree once, versus fifteen before**.
  Tests: `test/mcp_resources_test.dart` 16 → 37; full suite 932.
- Machine-checked structured-result contracts (2026-10-16, task 07):
  `lib/src/structured_results.dart` now carries an executable, developer-side
  contract for **ten** families — the eight originals plus the `audit_screen_health`
  and `navigate_to` pilots — (`StructuredSpec`/`StructuredField`,
  `structuredContracts`, `structuredProblems()`). It is deliberately **not** an
  MCP `outputSchema`, so `tools/list` is unchanged; `structuredShapes` (and thus
  `TOOLS.generated.md`) is rendered from the contracts, so a shape cannot drift
  from what the tests validate. "Predicate false" is now separated from "could
  not evaluate" everywhere it mattered: an explicit `status`
  (`refused`/`unavailable`/`partial`) plus `reason` on `run_on_devices`
  (with per-device `reached` and a distinct refusal verdict), `get_errors`,
  `wait_for`, `execute_action_chain`, `fill_form`, `verify_feature`, and the two
  pilots — so an unanswered app never reads as a clean screen or a passing check
  (a real `wait_for` timeout stays an evaluated verdict with `timedOut: true`).
  The audit pilot reports requested/visited/audited/failed/skipped, findings by
  category, `restored`/`incomplete`/`loading`; a failed or still-loading route is
  not clean. The navigation pilot reports requested/current route, wait status,
  completion and uncertainty. No new tool, no budget moved; structured payloads
  are 65–233 B. Tests: `test/structured_results_test.dart` 37 → 62; full suite
  957.
- Evidence-led curation and one contributor recipe (2026-10-16, task 08): the
  new `docs/MCP_DEVELOPMENT.md` is the single Dart-specific recipe (hypothesis
  first, tool/resource/prompt choice, the argument/effect/result contracts, test
  commands, the official Inspector, budgets, security,
  compatibility, required evidence). `.github/pull_request_template.md` records
  the effect/argument/result/guidance/fixture/migration decisions and the
  lower-never-raise budget rule. `test/docs_freshness_test.dart` (17 tests) fails
  when a published doc links a file that does not exist or repeats a stale tool
  count, and checks `ARCHITECTURE.md` names only real mixins — the deleted
  `TOOLS.md` was still referenced from four docs. Stale references corrected
  (`CLAUDE.md`/`README.md`/`packages/fp_server/README.md` 67 → 63;
  `docs/INDEX.md` categories/counts/size table replaced with a pointer to the
  generated inventory; `docs/ARCHITECTURE.md` 8 → the real 14 mixins, 13 → 12
  plugins, and the tap example no longer advises a redundant re-query). No
  production Dart changed. Static per-profile `tools/list` cost recorded (all 63
  tools 40 737 chars / 47 374 wire bytes; `zero_code` 15 / 9 698). Paid
  before/after curation is **inconclusive** — no approved comparable run, no
  money spent. Tests: `test/docs_freshness_test.dart` 17; full suite 974.
- The 12 features added on 2026-11-07 field-tested on hn_reader (macOS) and
  fixed the same day. Six did not work as shipped: `crawl_app` tapped "Open
  link" and Save (a real bookmark written) and recorded every edge as "/ → /";
  `locate_source_ast` always failed (read `source` as a string);
  `export_network_mocks` returned 0 mocks (read `requests`, the log is `logs`);
  `synthesize_golden_test` pumped `Text('<name>')`, not the screen;
  `simulate_viewport_matrix` only overrode MediaQuery (no real resize, so no
  overflows); `generate_test(fromCrash)` wrote a test it never ran. The
  rebuild, token and spacing audits flagged framework internals. Now: one
  shared cause fixed (`getNavigationStack` has `current`); crawl taps only
  rows/cards/tabs/destinations, one row per list; audits look only at widgets
  the app creates (`debugIsWidgetLocalCreation`) with file:line; the golden
  test pumps the real screen and runs; a crash repro runs and says
  reproduced or not (and what the steps don't carry); marks refuse when stale
  and keyed marks tap through the key; mock export says which bodies the log
  cut, and the Dio log keeps numbers as numbers. Rebuild counting starts on
  the first call: Flutter's `builtOnce` flag is only updated while
  `debugPrintRebuildDirtyWidgets` is on, and DevTools' rebuild tracking
  asserts no other hook is installed. Also: the server exits when the client
  closes stdin, and `doctor` checks the script of a `dart run` config in
  ~/.claude.json. Not yet field-tested: these on a phone or the web.

### Where the time goes (2026-12-28)

From 9,002 logged calls on a large app (2,793 Dart files), 19 sessions: 12,580 s in
tools, 31,041 s between calls (gaps under 2 minutes). In tools:
`execute_action_chain` 4,126 s (much of it the app's own waits), `hot_reload`
3,153 s (p50 11 s, p90 32 s), `launch_app` 1,560 s (p50 82 s). Single reads are
4-60 ms: making those faster changes nothing.

- Done: headless runs (`lib/src/headless.dart`), so agents no longer share one
  app or wait for native builds.
- Open: `hot_reload` on that app. `flutter run`'s own logs put a reload at
  1.2-5.8 s (6,705 libraries, mostly the VM's reload step), the tool at 11 s.
  Read the stages with `--trace` before changing anything; the machine was
  swapping, so measure on an idle one.
- Open: headless on an app that size, and on Linux and Windows.

### How to work (the method that found every real bug so far)

1. Build or extend a *real* feature in a real app (`../hn_reader`, or a new app
   for untested plugins — see §2.1).
2. Drive it only through FlutterPilot tools, like an agent would:
   `cd packages/fp_server && dart run tool/fp_bridge.dart -p ../../../hn_reader`
   then `curl -s localhost:8765 -d '{"name":"<tool>","arguments":{...}}'`.
   `tool/.fp/calls.jsonl` records latency and response size per call.
3. For each tool ask: did it do the thing? Is the response true? Is it small?
   Would an agent pick the right tool from its description?
4. Fix at the root, add a check to `e2e_test.dart` for anything user-visible,
   run all package tests + e2e before committing.
5. If a feature can't be made to work honestly, delete it.

### Gotchas that cost hours (don't rediscover them)

- **Android emulator without a GPU (`-gpu swiftshader_indirect`, CI):** the
  emulator process itself can die when Impeller draws (flutter/flutter#197912),
  on CI at the first capture at text scale 2. It looks like a frozen device.
  Run the app with `--no-enable-impeller` there.
- **Hidden windows:** when the app window is covered/minimized the OS reports
  `AppLifecycleState.hidden` and Flutter stops frames. The SDK now pumps forced
  frames while an agent is active (`_ensureFreshFrame` in `fp_sdk.dart`).
  If something looks stale, check `get_app_summary` → "App window: hidden".
- **Hot reload can't re-run global/static initializers or change registered
  service-extension closures** → SDK changes and provider definitions need
  `hot_restart`. In-app mocks/state reset on restart.
- **macOS 27.0.1 crash log:** the kernel no longer logs `name[pid]
  Corpse allowed`; ReportCrashService's "Parsing corpse data for pid N"
  is what says a process crashed (`native_crash.dart`, both are read).
- **App Nap (macOS):** a hidden/covered app is throttled to background
  priority after a while — every call 2–3× slower. The SDK holds an
  `NSProcessInfo` activity while an agent is active (`src/app_nap_ffi.dart`);
  when timing something, check `ps -o pri -p <pid>` (4 = napped).
- **macOS sandbox:** apps need `com.apple.security.network.client` in both
  entitlement files or all HTTP fails with `errno = 1`. `flutterpilot init`
  adds it; `flutterpilot doctor` checks it.
- **macOS sandboxed app + hot reload:** flutter_tools copies the kernel
  straight into the app's temp directory, which for a sandboxed app is inside
  `~/Library/Containers/<bundle id>`. macOS keeps other processes out of it
  unless the program that ran `flutter run` has App Management (or Full Disk
  Access), so hot reload from an agent fails with "failed to create file".
  `hot_reload` now says so (`reload_failure.dart`); it is not a compile error.
  flutter_tools always writes this file directly for desktop devices
  (`DesktopDevice.createDevFSWriter` → `LocalDevFSWriter`, no flag), so
  `fp init` turns `app-sandbox` off in DebugProfile.entitlements only.
- **Riverpod 3 retries failed providers forever by default** (endless spinner).
- **`dart format` on a whole directory reformats unrelated files** → format
  only files you touched.
- Shell: BSD `sed` has no `\|`; zsh doesn't word-split `$VAR` into a command;
  never `git stash` during a merge (drops `MERGE_HEAD`).
- Tests mocking gestures: an empty `SizedBox` under a `GestureDetector` is not
  hittable unless `behavior: HitTestBehavior.opaque` (that's real Flutter).

---

## Rules for agents working on this repo

Learned from reviewing agent-made changes:

1. **Work on a branch and commit.** Uncommitted work in the main checkout is
   invisible to reviewers and easy to lose.
2. **Run `tool/e2e_test.dart` before saying "done".** In one review, the e2e
   test would have shown 5 action tools returning errors (a missing `await`
   on a function made async) — the unit tests were all green.
3. **Add a test for every behaviour you change.** ~800 changed lines with zero
   new tests means nothing proves the changes work.
4. **Change both ends.** A server feature that reads a field the SDK never
   sends (e.g. error `severity`) silently does nothing. Verify in the real app.
5. **Version ranges must include today's release.** Twice an agent capped a
   plugin below the current major (`flutter_bloc ^8`, then `go_router <16`,
   `connectivity_plus <7`, Firebase, secure_storage) — every up-to-date app,
   including `../hn_reader`, failed `pub get`. Upper bound = next major after
   the latest on pub.dev, and verify with `flutter pub upgrade` + tests.
6. **Code injected into a user's `main.dart` must compile** on the template,
   `runApp(const MaterialApp(...))`, and arrow `main() =>` apps; `init`
   unit tests cover these now.
7. **Schema first.** A parameter alias only helps if the tool's JSON schema
   accepts the new name — MCP validates arguments before your code runs.

## 1. Finish the cleanup (small, do first)

Each item was observed in the field test; file:line pointers are in git history
of PR #1.

**Status (2026-09-27, second agent + review):** items 1–13 are addressed:
perf tools deleted, `key`/`target` accepted by every widget tool (schema and
callbacks), Riverpod state accepts plain values and short names without
`--allow-destructive`, `exec_sql_query` auto-detects, Dio logs bodies,
plugins have explicit `register()`, crash report 41 KB → ~4.5 KB with the
failing line, overflows no longer mark the app unstable, keyboard dispatch
uses one path, post-action state waits for route transitions. **Follow-up (agent + review):** `init` now injects the
text-scale/locale wiring (only the parts that can take effect; arrow `main`
supported; import guaranteed), `wait_for_widget` removed, navigation waits for
route transitions before the next tap, plugin version ranges bounded to the
current major. §1 is done.

**Loose ends closed (2026-09-27, branch `chore/ci-and-section1-loose-ends`):**
- CI had failed at the format step on *every* run since it was added, so
  analyze and tests never ran there. One format-only commit; CI now runs
  format, analyze, tests, the plugin-range check and the macOS e2e.
- `tool/check_plugin_ranges.dart` (repo root) fails when a plugin's
  constraint rejects the latest release of its host package; CI runs it on
  every push and weekly (cron), so a new go_router/flutter_bloc major shows
  up without anyone pushing.
- Fleet: after the app restarted on a new port, the active device kept its
  dead URI; the connect path now refreshes it.
- README tool list rewritten without counts (it named four tools that no
  longer exist); `TOOLS.generated.md` is the reference.
- `analyze-and-test`, `e2e-apple-web (macos|ios|web)` and `e2e-android`
  are required status checks on `main` (2026-09-29).

Items 1–9 were re-checked on hn_reader on 2026-10-01; all are closed:

1. ~~**Weak perf tools**~~ — removed (§4.2, §9): `get_perf_metrics`,
   `get_gc_stats`, `audit_memory_health`, `enable_widget_rebuild_tracking`.
   Their jobs: `profile_frame_budget`, `profile_action` (rebuilt widgets),
   `get_memory_details`.
2. ~~**Consistent parameters**~~ — done: one `key` noun with aliases
   (`param_aliases.dart`, accepted by the schemas); `wait_for` replaced
   `wait_for_widget`/`wait_for_condition`.
3. ~~**State tools**~~ — done: `set_state` (Riverpod/Bloc) needs no
   `--allow-destructive`, takes plain values and matches names loosely
   ("Feed" → `NotifierProvider<FeedNotifier, Feed>`). Enum states (`Feed`,
   `ThemeMode`) failed with a raw cast error; now the message says the
   state is an enum and to drive the UI, and an int sets a double state
   (finding #284).
4. ~~**`exec_sql_query`**~~ — done: with one database registered it needs
   no name (hn_reader's sqflite bookmarks).
5. ~~**Dio plugin**~~ — done: bodies (truncated, redacted), errors and
   mocked responses in `get_network_logs`.
6. ~~**Plugin registration timing**~~ — done: every plugin has a static
   `register()`, and `init` wires it.
7. ~~**Response size budget**~~ — done: `get_errors(report: true)` is
   ≤ 2 KB in e2e; summary and tree are budgeted there too (§10).
8. ~~**Small bugs**~~ — done or gone: TextField `isEnabled` is right;
   `list_connected_devices` lists the auto-discovered app as `default`;
   `set_device_rotation` and `jump_to_screen` were removed; responses wait
   for transitions (item 13); pull to refresh fixed in #57.
9. ~~**Docs sweep**~~ — done: `TOOLS.md` deleted (`TOOLS.generated.md`
   is generated); the README's last tool-category count removed.

10. **Self-heal is alarmist and heavy:** done. Layout overflows are
    warnings (SDK `severity`), not uncaught exceptions: no flag, no
    notification. An uncaught exception notifies the client once per distinct
    exception until the next hot reload (MCP log level `error`, no
    "CRITICAL"). `get_errors(report: true)` is built on demand from 5 calls
    (no widget tree): exception, the app's frames only (FlutterPilot and
    `dart:` frames are counted, not shown), route, clipped state, last 6
    requests — 3.5 KB → 0.4 KB in the e2e fixture. Layout errors name the
    culprit as `Row (lib/main.dart:81:44)`. Proven by the fixture's Crash and
    Squeeze buttons (e2e). Round 12 of `docs/field-test-findings.md`.
11. **Keyboard simulator:** done. It already used one path
    (`KeyEventManager.handleKeyData`, synthesized); the e2e fixture now
    counts key-downs per key to keep it that way. What didn't work: editing
    keys in a text field on macOS/iOS reported success and changed nothing
    (editing comes from the OS input client). If the key event leaves the
    focused field unchanged, the SDK applies the edit a key press makes
    (character, Backspace/Delete, arrows, Home/End, select-all) as user input
    — on Android/Linux/Windows Flutter's own shortcuts already do, and
    nothing is applied twice (widget tests on all six platforms). `press_key`
    reports the field's text and cursor. `enter_text` left the whole text
    selected on desktop (focus selects all); the cursor now ends up at the
    end. Round 13 of `docs/field-test-findings.md`.
12. **Text scale / locale overrides:** done, with no wiring at all instead
    of `init` wrapping MaterialApp (which missed apps whose MaterialApp is
    not in main.dart, has its own `builder:`/`locale:`, or is Cupertino).
    The locale goes to the app as a device locale change
    (`dispatchLocalesChanged`) and resolves through its `supportedLocales`;
    the text scale is put into the root MediaQuery (the one `View` builds
    from the device), rebuilt first and patched before anything below builds
    when a device change (keyboard, rotation, resize) refreshes it, and
    re-patched after hot reload. The response says what the app shows: an
    unsupported locale or an app that pins `locale:` or clamps text scaling
    is reported ("had no effect" / "partly applied"), not faked. `init` no
    longer rewrites MaterialApp; the notifiers are deprecated and old wiring
    keeps working. Round 14 of `docs/field-test-findings.md`.
13. **Settle timing:** done. Measured on a scratch go_router app and
    hn_reader: page, dialog, sheet and popup transitions were already
    waited out, but long-press, double-tap, fill_form(submitWith), swipe,
    drag, toggle and x/y taps weren't; drawers and tab switches (no route)
    answered mid-slide; navigation 250 ms after a tap read as "nothing
    changed"; tools failed as "not registered" right after a hot restart.
    Every mutating tool now reads the screen once routes are still and the
    on-screen text holds still between frames (text that keeps moving past
    600 ms is a loop — marquee, pulsing badge — and is ignored, and
    remembered); an action that changed nothing is watched 0.5 s more and
    says so; a progress indicator on screen is reported ("may still be
    loading"). Hot restart answers once the new isolate drew its first frame
    and registered FlutterPilot. Round 15 of `docs/field-test-findings.md`.

## 2. Coverage the product claims but hasn't proven

1. **Second real app for untested plugins:** done for Bloc, Drift, Hive CE,
   secure_storage and Supabase — `../notes_app` (own git repo; local Supabase
   via `supabase start`, ports 553xx, test account in
   `supabase/seed_accounts.md`). 22 findings, all fixed: see
   `docs/field-test-findings.md` round 4. **Firebase:** the old plugin
   (Crashlytics/Analytics/Performance/FCM — no emulator for any; it only
   saw events the agent itself sent) was replaced by Auth + Firestore
   (`get_firebase_auth`, `query_firestore`), field-tested in
   `../firebase_app` against the local emulators (`firebase emulators:start
   --only auth,firestore --project demo-flutterpilot`, needs Java). Plain
   `hive` 2.2.3 checked in `../hive_app`. Findings: round 9. §2.1 is done.
2. **Mobile + web:** e2e done — identical results on macOS, iOS simulator,
   Android emulator and Chrome (tap, text, keys, secondary tap, pinch,
   rotation, chains, hot reload + restart; web via DWDS). The `native_*`
   tools are listed only when the app runs on iOS and `idb`/`xcrun` exist
   (`tools/list_changed`). Native tools field-tested on the iOS simulator
   with idb (`../native_app`: location permission alert, text input,
   backgrounding; round 8 of `docs/field-test-findings.md`), e2e checks
   them when idb is present. Left: a real app on a physical phone
   (`../native_app` is ready; needs Xcode signed in to an Apple ID).
3. **Zero-code mode:** done — plain app on macOS + Chrome (`e2e_test.dart
   --zero-code`, in CI for macOS and web). Without the SDK only the 29 tools
   that work are listed (`zeroCodeTools` in `src/zero_code.dart`): tree,
   screenshot and errors come from Flutter's inspector, plus hot reload,
   debug toggles, memory/HTTP profiles and logs. Findings: round 6 of
   `docs/field-test-findings.md`. Left: driving the app (taps, text) would
   need expression evaluation — not attempted; iOS/Android zero-code
   untested.
4. **Multi-device fleet:** done — hn_reader on macOS + iPhone simulator and
   a plain app on Chrome through one server (round 7 of
   `docs/field-test-findings.md`). `deviceId` on 39 tools was ignored by
   most of them (answers came from the wrong device) and is gone:
   `switch_device` is the one way to target a device. Register checks the
   app is running and accepts the `http://` URI `flutter run` prints; list
   shows platform / app / SDK / "not running"; a failed switch stays on the
   current device. e2e checks register/list/switch/refusals. Running the
   same flow on several devices at once: done (§8 "Parallel devices").
5. **VS Code extension:** removed. It had never worked: it sent `tools/call`
   without the MCP `initialize` handshake (every call rejected), found the
   server via a path that exists only inside this repo, polled tools that
   don't exist (`get_bloc_state`), had no icon and no tests, and ran a
   private server the AI agent never talks to. VS Code agents use the
   `.vscode/mcp.json` config in the README, which §3.2 (`flutterpilot mcp
   install`) writes. Not yet verified inside VS Code itself.
6. **CI:** done. `unit.yml`: format + analyze + tests + plugin-range check on
   Linux, server and CLI tests on Windows. `ci.yml`: `e2e_test.dart` on macOS
   and Chrome (macos runner) and Android emulator (Linux + KVM), plus the iOS
   simulator on `main` and the weekly cron only. `main` has no required checks.

## 3. Setup that "just works"

1. **No `-p` needed:** done for clients that share workspace folders. Without
   `-p` the server asks the client for its roots (`roots/list`, again on
   `roots/list_changed`) and looks for `.dart_tool/flutterpilot_vm_uri` in the
   working directory and each root, 3 levels deep (monorepos; skips build,
   hidden, `node_modules`, a project's platform folders); several live apps →
   the most recently launched. Removed what never worked: probing fixed ports
   (8080 etc. — any web server passed for a VM service) and reading temp/json
   files nothing writes. "No app" errors say how to make the app findable.
   e2e: a server started in an empty folder finds the app only through roots.
   A plain `flutter run` / IDE launch writes no URI file: found through the
   Dart Tooling Daemon since §8's interop (below).
2. **`flutterpilot mcp install`:** done. In the app folder it compiles the
   server (next to the CLI: a checkout or the `pub global activate` clone;
   `--local`, `--no-compile` for `dart run`) and adds `flutterpilot` to
   `.mcp.json` (Claude Code), `.cursor/mcp.json`, `.vscode/mcp.json`
   (`${workspaceFolder}`) — the clients the project uses, or `--client`.
   Other servers and keys are kept; a JSONC file is left alone with the
   entry printed; reinstalling is a no-op. Prints the user-scope
   `claude mcp add` line (no `-p`: Claude Code starts servers in the project).
   `init` ends with it, `dev` suggests it when no config has FlutterPilot.
   e2e starts the server exactly as `.mcp.json` says and drives the app.
   Since 2026-10-01 also Codex (`.codex/config.toml`, TOML), Gemini CLI,
   Antigravity, Zed, opencode, Junie, Kiro and Roo Code, each in its
   documented format (finding #300); the entry is printed for clients with
   only a user-level config. `--static-tools` for clients that don't
   refresh the tool list. Checked with the CLIs themselves: opencode
   (connected), Codex and Gemini CLI (entry read). Not yet verified inside
   Cursor, VS Code, Antigravity, Zed, Junie, Kiro or Roo Code themselves.
3. **Publish to pub.dev:** ready; the upload itself is the owner's step
   (see `RELEASING.md`). All 15 packages pass `pub publish --dry-run` with
   0 warnings (`tool/publish_check.dart`, publish order; the plugins get a
   temporary override to the checkout's SDK until pub.dev has it). Every
   package has a README, LICENSE and CHANGELOG, and the plugin READMEs were
   rewritten from one table (host package, wiring line, tools). `init
   --source auto` (the default) uses `^0.1.0` from pub.dev once
   `fp_sdk` is there, with no dependency_overrides (it drops the
   one a git init left), and git until then. A CLI installed from pub.dev
   has no server beside it: `mcp install` builds one from
   `~/.flutterpilot/server`, a package depending on `fp_server`
   whose bin calls `runFlutterPilotServer` (the server's CLI now lives in
   its library). All 15 names were free on pub.dev on 2026-09-28.
4. **`flutterpilot doctor`:** done. From the files: SDK added and
   `FlutterPilot.initialize()` called; for each package with a plugin, the
   plugin added and wired (its `…Pilot…` symbol used in lib/); macOS
   `network.client` (❌ for apps with a networking package, else ⚠️); an MCP
   config whose server exists. From the running app (the URI file, over the
   VM service): SDK registered, each plugin's extension registered (else
   the wiring line + "hot restart"); zero-code apps are fine as such. Each
   problem prints the exact fix; exit 1 on problems. Tried on hn_reader
   (running: all ✅), notes_app, firebase_app/hive_app/plain_app (missing
   network.client). e2e runs it against the fixture (SDK + Dio registered,
   MCP config) and a zero-code app. `init` adds the entitlement to both
   macOS entitlement files when the project has a macOS runner (an existing
   key, even `false`, is left alone); none → nothing to do.

## 4. Token efficiency (agents pay for every tool and every byte)

1. **Expose only relevant tools:** done — a plugin's tools are listed once
   the app registers that plugin's extensions (`pluginToolExtensions` in
   `src/plugin_tools.dart`, 35 tools), per device, recomputed when extensions
   are added (debounced: one `tools/list_changed`). on macOS every app got
   119 tools / 68 KB of definitions; now hn_reader (6 plugins) 104 / 57 KB,
   a Hive-only app 86 / 45 KB, the e2e fixture (Dio) 88.
   Native tools only on iOS; zero-code apps 29. Round 10 of
   `docs/field-test-findings.md`.
2. **Shrink further:** done — 125 → 62 tools (58 → 34 KB of definitions with
   every plugin; the e2e fixture 88 → 42 tools, hn_reader 104 → 48).
   Families became one tool with a parameter: `tap_widget` (`gesture`
   double/long/secondary, `waitFor`), `wait_for` (key/route/animations/state/
   frames), `navigate_to` (deep links, go_router push/replace),
   `get_navigation_stack` (go_router routes/history), `set_app_settings`
   (theme, locale, textScale, orientation, debug overlays), `assert_widget`,
   `get_state` / `set_state` (Riverpod + Bloc), `hot_reload` (`restart`),
   `get_errors` (`report`), `compare_screenshot` (`save`), `get_widget_tree`
   (`diff`), and `clear`/`delete` flags on the log, profile, mock and storage
   tools. Deleted: `read_dart_file` / `list_dart_files` / `get_build_config`,
   `start_recording` / `stop_and_generate_test` (recorded only the agent's
   own actions), `get_stream_logs` (nothing fed it), `get_recent_events`,
   the sqflite/drift table listers (`exec_sql_query` on sqlite_master).
   `tool_registration_test` fails above 80. Round 11 of
   `docs/field-test-findings.md`.
3. **Tool descriptions:** done — every description says what the tool
   returns and when to use it (or what to use instead); no "CALL THIS",
   "PREREQUISITES", speed claims or emoji, no "needs the X plugin" (plugin
   tools are only listed when the plugin is there), no implementation
   details (idb commands, pointer maths). `tool_registration_test` rejects
   selling phrases and descriptions over 600 chars. Responses lost their
   emoji banners too (audit, action chain, compare, connect).
4. **Argument robustness:** done — one place before any tool callback brings
   each argument to the schema's type where the intent is unambiguous
   (`"100"` → 100, `12.0` → 12, `"true"` → true, a stringified `"[{...}]"` or
   `"{...}"` for an array/object, a case-folded enum) and otherwise refuses,
   naming the argument, the expected type and an example. A cast error used to
   reach `_registerTool`'s catch-all, which answered "the app was busy, retry"
   and sent the agent round the same broken call; a type error now points at
   `tools/list`. `arg_coercion_test` covers every rule (including nested
   `steps[].arguments`); `tool_argument_fuzz_test` fuzzes all 63 tools. A
   property whose schema declares no `type` at all (`set_state.value`,
   `mock_platform_channel.result`/`event`) passes through untouched.
5. **Measure the surface:** done — `dart run
   packages/fp_server/tool/tool_list_report.dart` prints what each
   app profile pays for `tools/list` (bytes per tool, sorted, with a total and
   a token estimate) for `all`, `sdk_no_plugins`, `sdk_dio`, `sdk_lab_shop`,
   `sdk_lab_notes`, `zero_code` and `profile_build`; `--json` writes the same
   for the tool-merging task. The measure is one function
   (`src/tool_list_bytes.dart`) the budget test and the report share. The
   server now writes the tools a session was offered to the call log when the
   list changes, and `flutterpilot stats` names what was listed but never
   called, adds p50/p90 response size (an average hides the one 40 KB
   `get_widget_tree`), takes several logs and has `--json`.
6. **Capped lists say so:** done (2026-10-14) — every server-side cap ends its
   response with one line from a single helper (`src/truncation.dart`), e.g.
   "Showing 100 of 342 matching log entries (newest kept). Narrow with level,
   query, sinceSeconds or logger, or raise limit (max 500)." Covered:
   `get_debug_logs`, `get_state(history: true)`, `exec_sql_query`,
   `get_http_profile`, `get_memory_details(classes: true)`, `get_app_summary`,
   `query_supabase_table` and `query_firestore`; a list that was not cut gets
   no line, and an uncounted total reads "at least N+1". Caps that live in the
   SDK are unchanged (protocol frozen) and named as candidates.
7. **Consolidate the gesture tools (task 04):** done — `swipe_widget`,
   `drag_widget`, `pinch_zoom`, `focus_widget` and `set_slider_value` became
   one `gesture_widget(key, gesture: swipe | drag | pinch | focus | slide)`.
   A mode's arguments are refused in another mode, and a step that still
   names an old tool runs the new one (`src/retired_tools.dart`, so
   `execute_action_chain`, `run_on_devices`, `profile_action` and a leak
   `cycle` keep working). `sdk_lab_shop` 52 → 48 tools and 34 179 → 33 594
   bytes (−1.7 %); the merged tool is 1 495 bytes, 26 % under the 2 022 the
   five cost. The task's other candidates (C1, C2, C4, C5) were left alone:
   each merged description came out less than 25 % shorter than the tools it
   replaced, the task's own test for whether a merge is worth it, so the whole
   list was worth ~3 % against the 15 % the task asked for — the tools are
   already one-per-family with short descriptions.
8. **A core profile for a client with a tool limit (task 08):** done —
   `--tools core|all` on the server and `flutterpilot mcp install --tools
   core` (`all` is the default: nothing changes for existing users).
   `coreTools` (`lib/src/tool_profiles.dart`) is 29 names: every tool task 01's
   14 eval tasks name, plus what an agent needs to recover
   (`get_app_summary`, `get_errors`, `get_debug_logs`, `hot_reload`,
   `launch_app`) and the interaction basics - 20 363 bytes. Task 12
   re-measured the limit it has to fit (2026-10-14): Cursor's MCP docs state
   no tool limit any more, VS Code's Copilot errors above 128 tools per
   request, Claude Code states no fixed per-server cap, and the Dart MCP
   server as `mcp install` writes it lists 4 - so 29 + 4 + 5 fits with room
   and nothing was cut. It is *intersected* with what works for the app (a
   zero-code app sees `coreTools ∩ zeroCodeTools`), never added to it, and a
   step that names a hidden tool is refused instead of running hidden.
   `get_app_summary(setup: true)` and `flutterpilot doctor` say which profile
   is in use.

## 5. DevTools parity — what developers actually open DevTools for

Highest value first. Each should answer a *why*, not just dump data.

1. ~~**"What code draws this?"**~~ — done (2026-09-28): `inspect_widget(key |
   x,y)` returns the creation location (file:line:col) of the widget or, for
   a framework widget, of the app widget that builds it, plus up to 8 app
   ancestors with their locations. Debug builds only (says so otherwise);
   SDK only (zero-code's `get_widget_tree` already carries `loc`). Findings
   #207–209, e2e check "inspect_widget names the source line".
2. ~~**CPU profile around an action**~~ — done (2026-09-28):
   `profile_action(tool, arguments, durationMs)` runs an action tool while
   sampling the UI isolate (250 µs), then returns app functions by
   self/total ms with file:line and the hottest framework functions with
   the app caller. Samples FlutterPilot itself caused (reading the screen
   after the action) are left out. Paths map to packages through the
   app's `package_config.json` (the VM reports path deps as file paths).
   Findings #210–213, e2e checks "profile_action …".
3. ~~**Jank explanation**~~ — done (2026-09-28), in `profile_action` (no new
   tool): the VM timeline of the same window gives each frame's UI time
   (build/layout/paint/compositing/post-frame), its raster time, and the
   app widgets that rebuilt (`ext.flutter.profileUserWidgetBuilds`, self
   time per type); frames over the display's budget are explained, the
   rest summarised. The AI tap overlay is switched off while profiling
   (it animates every frame). Findings #214–217.
4. ~~**Layout explorer**~~ — done (2026-09-28), as `inspect_widget(...,
   layout: true)` (no new tool): constraints and size of each render box
   from the widget up (identical wrappers folded), flex fit, and issues
   explained — a Row/Column overflow by how much and which children fill
   it (named as the app wrote them: `Text lib/…:32 (RichText)`), a 0-wide
   box and which ancestor gave it max 0. Works without source locations
   (profile builds). Findings #218–220.
5. ~~**Memory leak check**~~ — done (2026-09-29), as `get_memory_details(cycle,
   times)` (no new tool): one warm-up, then GC'd allocation profiles after
   each round; classes that gain instances every round (framework ones
   only when steady and in a library — the debug JIT's Code/ICData grow
   unevenly), confirmed by a last round whose new instances must survive
   GC, with the retaining path of such an instance and who holds it (app,
   framework only, or FlutterPilot itself). leak_tracker not needed.
   Findings #221–224.
6. ~~**Network detail**~~ — done (2026-09-29): `get_http_profile` numbers
   requests (`#23`, position since the last clear), filters by `url`, and
   `id: 23` returns one in full via `getHttpProfileRequest`: connection
   timeline, redirects, error, request/response headers and bodies (JSON
   compact, capped at 3000 chars, binary as a size). Credential headers and
   secret-looking JSON/form fields are masked. The listed duration was the
   time to *send* the request; it now runs to the end of the response.
   Findings #225–227.
7. ~~**Accessibility audit**~~ — done (2026-09-29), in `audit_screen_health`
   (no new tool): from the semantics tree, tappable nodes with no
   label/tooltip (grouped per source, attributed to the widget that adds
   the tap action, with a hint when it covers a labeled control with the
   same box); WCAG contrast of every on-screen text from the rendered
   pixels (text color from its style when opaque; 4.5:1, large 3:1); the
   screen reader order of the controls and where it jumps back up.
   Findings #228–231.
8. ~~**Native crash reason**~~ — done (2026-09-29), with no new tool: when
   the connection drops, the next tool's error says whether the app
   crashed and why. Apple (macOS apps, iOS simulator apps): the kernel logs
   a crash at once (`name[pid] Corpse allowed`; a normal exit has none),
   the uncaught NSException message comes from the app's log (`log show`,
   in the simulator via `simctl spawn`), and ~20 s later the `.ips` report
   in `~/Library/Logs/DiagnosticReports` adds the kind, the frames where it
   was thrown (system frames on top skipped) and the report path. Android:
   `adb logcat -b crash` (Kotlin/Java `FATAL EXCEPTION` or a native signal
   with its abort message), unit-tested only (no emulator here). Not
   covered: (a physical iPhone's reports are fetched with `devicectl` since 2026-10-12), and
   an app that dies before FlutterPilot connected (no pid to match).
   Findings #232–235.

## 6. ~~Test generation done right~~ — done (2026-09-29)

`generate_test` (one tool): `start: true` hot-restarts the app and records
from there, as the test starts from `main()`. The SDK records each action at
the point it resolves its widget, with a `flutter_test` finder for that
widget alone on screen (key, also on an ancestor drawn in the same box →
unique text → tooltip → type with text → the same inside the nearest
uniquely keyed ancestor → by type and position, flagged as fragile); a tap
that had to scroll records `scrollUntilVisible` on the same Scrollable;
coordinate taps become taps on the control drawn there. Assertions
(`assert_widget`, `wait_for`) become waits and expects; mocked responses
become `DioPilotInterceptor.mock` calls (new public API) in order;
obscured text becomes `--dart-define` values, never written.
`name: "x"` writes `integration_test/x_test.dart`, formats it, adds
`integration_test` to dev_dependencies if missing, **runs it** on the same
device (`flutter test -d`) and reports passed, or the step it failed at with
the framework's message. Not replayed (listed in the response):
`navigate_to`, a gesture slide, keys without a test equivalent. Not
recorded: taps by the user's own hand. Findings #236–239.

## 7. ~~State time travel done right~~ — done (2026-09-29), as scenarios

The "simpler and more honest" version: `scenario` (one tool).
`save: "name"` writes `flutterpilot/scenarios/<name>.json` in the app — the
route (go_router location, else the top route), all SharedPreferences except
sensitive keys, the active Dio mocks (new `ext.flutterpilot.getHttpMocks`),
and the Riverpod/Bloc values `set_state` can put back (bool/number/String;
plugins report values as `toString()`, so enums, lists and classes are
listed as not saved). `load: "name"` replaces the preferences (needs
`--allow-destructive`), leaves the mocks for after the restart in a file in
the app's temp folder (`FlutterPilot.takeRestartData`; the Dio plugin applies
them in `register()`, before the first request), hot-restarts, goes to the
route and sets the state. No argument lists them. Not a snapshot of
everything: provider values are set behind the widgets (a TextField keeps its
own text), and databases, secure storage and files are not captured.
Findings #240–243.

## 8. Longer-term vision

- ~~**Verify-a-feature macro**~~ — done (2026-09-29): `verify_feature`.
  The agent gives the criteria (optionally a scenario to start from), picks
  each criterion in turn, drives and checks as usual; every action and check
  is recorded against the current criterion, and closing one adds the HTTP
  requests made meanwhile (dart:io profile), the app's new errors and a
  screenshot. A pass needs a passing check, no failed check and no error
  (overflows are warnings); driven but unchecked is NOT VERIFIED — the
  agent's say-so is not evidence. `finish` writes
  `flutterpilot/reports/<feature>-<time>/report.md` in the app. Findings
  #244–247.
- ~~**Interop with the official Dart & Flutter MCP server**~~ — done
  (2026-09-29). Checked against `dart mcp-server` 1.1.2 (Dart 3.13). Its
  default tools overlap ours on hot reload/restart, runtime errors, the
  widget inspector and Flutter Driver; `run_tests`, `dart_format`/`dart_fix`
  and `launch_app` are off by default (its choice, kept). `flutterpilot mcp
  install` adds it as `dart` with `--disable flutter,dart_tooling_daemon`:
  the agent gets its analyzer, `lsp` and pub, and our running-app tools, one
  of each. A Dart MCP server already configured is kept, with that advice.
  The DTD, shared: `flutter run`, the IDEs and Dart's `launch_app` register
  apps with a tooling daemon, so the server (and `doctor`) find apps through
  `dart tooling-daemon --list` and `ConnectedApp.getVmServices` besides the
  URI file — a plain `flutter run` works now. Daemons whose workspace is a
  root, in one (3 levels) or above one (an IDE workspace: the package name
  must match); the newest launch wins across both. e2e: with the URI file
  hidden, a fresh server and doctor find the app; the installed Dart server
  lists `analyze_files` and none of the running-app tools. Not covered: a
  daemon's workspace far above the project without a pubspec name to match;
  web apps through DTD. Findings #257–259.
- ~~**Profile-mode support**~~ — done (2026-09-29). The server reads the
  build mode from the VM (`precompiled_mode`) on connect; the summary says
  "Build: profile", `profile_action` / `profile_frame_budget` say which
  build their numbers come from, and `hot_reload`, `generate_test` and
  `scenario` are not listed for profile builds (hot_reload explains why if
  called). SDK: source locations require a debug build (profile builds
  report creation tracking on but record no locations or `debugCreator`),
  and hit testing falls back to the element tree, so `inspect_widget(x, y,
  layout: true)` and coordinate taps in recordings work in profile. On
  hn_reader the same feed switch: debug 219 ms Dart, 2 janky frames, widget
  builds 12.7 ms; profile 87 ms, none, 1.0 ms. Not covered: zero-code apps
  in profile (the inspector extensions they rely on are debug-only), e2e in
  profile. Findings #248–251.
- ~~**Parallel devices**~~ — done (2026-10-01): `run_on_devices(steps,
  devices?)` runs tool calls (taps, text, keys, scrolls, forms, navigation,
  assert_widget, wait_for, mocks) on several registered devices at once,
  each on its own connection (a Zone pins every call of a device's run; the
  active device and its event streams are untouched), each stopping at its
  first failed step. The report groups agreeing devices ("✅ all"), then
  lists how the final screens differ: route, tappable elements grouped by
  the devices that have them, and errors raised during the run (the SDK's
  snapshot now carries a running error total and the last message). Listed
  once two devices are registered. hn_reader on iPhone 17 simulator + macOS:
  4 steps in 1.7 s; the "Best" feed raised 13 overflow errors on the
  iPhone only. With a third (stale) build: 400 ms, and its older tab labels
  showed up as a difference. e2e (macOS): a second copy of the fixture
  started from its built app. Web: the example todo app on macOS + Chrome
  ran the 500-mock → pull-to-refresh → assert → Retry flow in ~1 s; a
  bigger screen showing more rows is named as such (#288). Android
  (emulator, API 36) + macOS: the walkthrough plus adding a todo, 10 steps
  in 2.9 s, after a fix — pull to refresh now answers with the refresh's
  result (#289). Not covered: zero-code devices (the step tools need the
  SDK). Findings #285–290.
- ~~**Security review**~~ — done (2026-09-29): `docs/security-review.md`.
  Fixed: obscured field text in widget properties/tree, credentials in
  logs/errors/URLs/state (one redactor, SDK and server), `exec_sql_query`
  write bypasses (`WITH … DELETE`, writing PRAGMAs), the shell bridge
  answering browsers, generate_test secrets on the command line. Remote
  connections, destructive gating, secure storage and process launches
  reviewed OK. An e2e sweep plants secrets in the fixture and checks every
  read tool. Findings #252–256.
- ~~**Docs site + short demo**~~ — done (2026-10-01): `site/index.html`, one
  self-contained page: the loop recorded on the example app (offline →
  pull to refresh → a message that doesn't say why → `inspect_widget` →
  fix → `hot_reload` → `assert_widget`; 15 calls, 2.8 s of tool time), real
  responses and before/after screenshots, setup, what the tools cover.
  `.github/workflows/pages.yml` publishes `site/` when run by hand, once
  Pages is enabled (Settings → Pages → Source: GitHub Actions). Exploring
  the example for it found #291 (audit). Finding #292.

---

## 9. Code not yet reviewed in a real app (suspect until proven)

These exist and compile, but nobody has checked them against real behaviour.
Review each the same way as PR #1 — keep, fix, or delete:

- ~~**`ai_overlay_manager.dart`**~~ — done (2026-09-29): kept. Trees,
  finders and tappable lists already skipped it. Screenshots left it out only
  by accident: they captured the bottom page's repaint boundary, which also
  left out every dialog, menu and sheet on the root navigator (and the debug
  banner). They now capture the whole window, after the frame that takes the
  badge off; the contrast audit reads the same pixels.
- ~~**`operation_scheduler.dart` + `get_operation` / `async:true` /
  `operationDeadlineMs`**~~ — done (2026-09-29): async, cancel and the
  per-call deadline are gone (only six fast read tools had them; the slow
  ones never did). The scheduler stays: mutations run in order and reads
  wait for them; every call has a fixed 30 s deadline.
- ~~**`scroll_simulator.dart`**~~ — done (2026-09-29): rewritten. On a
  lab app (500-item list, list opened mid-way, horizontal rows in a vertical
  list, reversed list, grid) the swipes reached only items already built:
  everything else failed after 3–7 s, nested lists crashed, and "Item 3"
  tapped "Item 399" (a partial match). It now pages each list's
  ScrollPosition (both directions, then the lists across its axis), matches
  whole text while searching, puts lists back when not found, and builds
  without waiting for a frame while the window is hidden: 0.3–3 s, nested
  ~5 s, not found ~2 s. `maxAttempts` is gone; the limit is 10 s.
- ~~**`stream_inspector.dart`**~~ — done (2026-09-29): deleted, with six
  more SDK extensions no tool called (`tapAt`, `jumpToScreen`,
  `getPerfMetrics`, `getDebugLogs`, `auditMemoryHealth` + `MemoryAuditor`).
  A server test now fails when the SDK registers an extension no tool calls.
- ~~**`flight_recorder.dart`**, `get_flight_log`~~ — done (2026-09-30):
  deleted. On hn_reader it saw only raw pointer-downs (no routes, keys or
  text) and froze after the first error; §6 was built without it. Found
  on the way: `navigate_to` to an unknown go_router route said it arrived
  and our listener threw in the app; now refused with the app's routes.
  Findings #273–274.
- ~~**`native_automation_tools.dart`**~~ — done in §2.2 (iOS only, field-tested).
- ~~**Plugin write tools**~~ — checked (2026-09-30): `supabase_session`,
  `set_secure_storage_key`, `set_shared_preference` need
  `--allow-destructive` and say so; the Firebase write tools are gone
  (§2.1). Finding #275.
- ~~**Example app**~~ — done (2026-10-01): replaced by a small todo app
  (Dio, Riverpod, go_router, shared_preferences) with a widget test and a
  walkthrough in its README, run through the bridge. It found three bugs:
  mocked error statuses reached the app as successes, a swipe never
  pulled to refresh on Apple physics (§1.8's open item), and controls named
  only by `semanticLabel` couldn't be found. Findings #276–280.

## 10. ~~Performance targets~~ — met (2026-10-01)

Debug mode, macOS, `../hn_reader` with its window hidden; `e2e_test.dart`
asserts them ("budget: …", medians of 5 calls; 3× + 100 ms on CI and other devices).

| Operation | Was | Now | Target |
|---|---|---|---|
| Trivial read (nav stack, errors) | 15–30 ms | 1–2 ms | < 20 ms |
| `get_widget_tree` (HN feed) | 40–120 ms, ~14 KB | 5 ms, 6.9 KB | < 60 ms, < 8 KB |
| `get_app_summary` | 100–180 ms, ~1–2 KB | 5 ms, ~1.5 KB | < 80 ms |
| `tap_widget` incl. post-action state | 300–450 ms | ~155 ms | < 200 ms |
| `findElement` (`assert_widget`) | ~10 ms | 1 ms | < 10 ms |

The old numbers were mostly macOS App Nap throttling the hidden app; the SDK
now holds an activity while an agent is active (findings #281–283). The
frame pump runs at 60 Hz only for 2 s after a call or while an animation
ticks (~10 Hz otherwise: ~5% CPU instead of ~20%). A tap that changes nothing
still takes ~500 ms (it watches for a late effect, by design).

## 11. Local data in scenarios, plugins without hardware — done (2026-10-05)

Field-tested on Windows in `../pos_lab` (Drift cart, sqflite audit log, Hive
CE settings, geolocator, its own scanner EventChannel); findings #301–310.

- **Databases in `scenario`** (§7's "databases … are not captured"): save
  writes the rows of every registered Drift/sqflite database (`SqlSnapshot`
  in the SDK, through the app's own connection, so any platform and with
  the database open) and Hive boxes of plain values; load replaces them —
  each database in one transaction with foreign keys deferred, AUTOINCREMENT
  counters included — before the hot restart. One row per line in the file.
  Left out and named: tables over 1000 rows, tables with a credential-named
  column, virtual tables, boxes holding adapter objects. Rows only: a
  scenario is loaded into the schema the app has now, and one that no
  longer fits leaves that database unchanged and says why. Still not
  captured: secure storage, files.
- **`mock_platform_channel`**: answers the app's method calls on a channel
  (result or PlatformException; MethodChannel standard/JSON codecs, Pigeon
  message channels), delivers EventChannel events, and lists the calls the
  app made with whether a plugin answered. Needs FlutterPilot's binding
  (`FlutterPilotBinding`, created by `initialize()` when it is the first
  line of `main()` — `init` writes it that way now); an app with the old
  order is told so, and events work regardless. A scenario carries the
  mocks across its hot restart. Not covered: method calls from the platform
  to the app (`setMethodCallHandler`: push notifications, purchase
  updates), Pigeon replies holding Pigeon classes, replaying mocks in
  `generate_test` (the step is listed as not replayed), zero-code apps.
- **Windows**: `scenario`, `generate_test` and `verify_feature` took the
  app's folder as `/D:/app`; `generate_test` could not start `flutter.bat`;
  `e2e_test.dart -d windows` runs now, and the SDK suite passes there
  (#310). The server's full unit suite runs on Windows in the `Unit`
  workflow's `windows-process-code` job (task 20) — it used to run only the
  launcher and call-log files. Open: the Windows device e2e is not in CI.

## 12. Styles in numbers, keyboard inset, one URL failing — done (2026-10-05)

No new tools; field-tested on Windows in `../pos_lab` (findings #311–319).

- **`inspect_widget(style: true)`** (`StyleExplorer`): from the render
  objects of a widget and what it contains — each text's size, weight,
  color, font, line height, letter spacing (icons: size and color);
  paddings as `ltrb`; fills, gradients, borders, radii, elevation, opacity;
  and the nearest padding and fill around it. A Container's border is taken
  out of its padding and listed (`plusBorder`), so 16 reads as 16. Capped
  at 8 per kind. Not read: what the app's own CustomPainters draw (counted
  in a note), a TextField's underline/outline (InputDecorator paints it),
  images, per-span styles of `Text.rich` (flagged `mixed`).
- **`set_app_settings(keyboardInset:)`**: `viewInsets.bottom` (and no
  bottom padding) in the root MediaQuery, next to the text-scale override
  and put back the same way. The OS keyboard is not involved, so a control
  it would cover is reported as clipped, not hidden by a keyboard.
- **`set_app_settings(windowSize:)` on Windows**: PowerShell + user32 on
  the app's main window; the client area gets the requested size at the
  window's DPI. Linux is not covered.
- **`mock_http_response(error:)`**: `timeout` (a Dio receive timeout) or
  `connection`, per URL pattern, after `delayMs`; carried by scenarios and
  written into generated tests. Out-of-order responses need no feature:
  two patterns with different `delayMs`. Random drops and jitter were left
  out on purpose: a failure that can't be reproduced can't be kept as a
  test.
- Declined from the same list of suggestions: a route-map tool
  (`get_navigation_stack(routes: true)` has it for go_router), a lifecycle
  leak audit (`get_memory_details(cycle:)` is it), a one-call stress-test
  macro (three existing calls, and a fixed recipe hides which step failed).

## 13. State history, why a button is disabled — done (2026-10-05)

No new tools; field-tested on Windows in `../pos_lab` (findings #320–325).

- **`get_state(history: true)`**: `FlutterPilot.logStateChange` was an
  empty stub the Riverpod and Bloc plugins already called. It now keeps the
  last 50 changes (`StateHistory`): value with the one it replaced, created,
  disposed/closed (the plugins report that now), and route changes from
  `NavigationTracker` between them. Order and time only: no "caused by" —
  observers are not told, and in pos_lab the points reset was reported
  *before* the sign-out that triggered it, in the same millisecond.
- **Field errors** (`FormInspector`): `fieldError` on fields that show a
  validation error, `invalid` for what the validator says before anything
  is shown (asked the way `FormFieldState.isValid` asks, nothing appears),
  and the "is disabled" refusal lists the fields on screen that do not
  validate. No `get_form_status` tool: the same facts sit where the agent
  already looks. Not covered: custom validation outside `FormField`
  (a controller listener, a bloc), which leaves no validator to ask.
- Declined from the same list: freezing all animations (no framework switch
  stops every ticker without wrapping the app; looping animations are
  already ignored when settling), background-isolate errors (`compute`,
  `Isolate.run` and Drift's isolate hand their errors to the caller on the
  main isolate; only a hand-spawned isolate with no error listener is
  silent — untested whether the VM service reports it).

## 14. What agent transcripts showed — done (2026-10-11/12)

Found by reading 1,563 tool calls from real sessions on one app (now kept by
the server itself: `flutterpilot stats`).

- Agents rebuilt the app instead of hot-restarting it: `launch_app` (refuses
  with an app running, outlives the session), server instructions, the
  `• Code:` line when the app is behind the disk, compile errors returned by
  a failed `hot_reload`.
- Follow-up calls nobody needed: `wait_for` / `navigate_to` end with the
  screen, `navigate_to(waitFor:)`, the batching tip, "Tappable now" as a
  difference, SQL errors naming the real columns.
- Dead ends: `WHY:` on a call the app did not answer, `• Starting:` before
  runApp, `• Versions:` when SDK and server differ (protocol number, raise
  both together), doctor for a stale server binary and `tool/` entrypoints.
- A `Unit` workflow (Linux + Windows) on every PR — Windows runs the server's
  whole unit suite and the CLI (task 20); the device `CI` workflow is still
  disabled.

**Proven since (2026-10-12), each on a real app:**

- All four `WHY:` branches: busy in Dart (a `while (true)`), blocked
  outside Dart (`sleep()`; this found the diagnosis hanging on the blocked
  isolate), stopped at a breakpoint (now also answered at once on later
  calls), idle (a custom tool that never answers).
- `launch_app` on web (Chrome), an iOS simulator and an Android emulator:
  launch, drive, hot reload, refuse, relaunch, and a relaunch onto another
  device. The `• Code:` line on iOS and Android: right for an edit and for a
  touched pubspec.lock, silent on a fresh app.
- `• Versions:` against an app pinned to an SDK from before the protocol
  number; that app still works, without the newer responses.
- Behaviour, from 1,248 calls in 14 sessions on one app after these
  changes (before: 1,563 calls): `hot_reload` 54 calls to 2 `launch_app`
  (before 23 to ~14 rebuilds); `execute_action_chain` 140 to 136
  `tap_widget` (before 100 to 425); `tap_widget` then `tap_widget` 28
  times (before 152); `wait_for` then `get_app_summary` gone from the top
  pairs (before 51); `tap_widget` 350 characters on average (before 839).

- `launch_app` on a physical Android phone (TFY-LX1, Android 13) over USB:
  launch, taps, hot reload and restart, relaunch, the `• Code:` line with
  the phone's own clock (right for an edit and a touched pubspec.lock,
  silent on a fresh app), and an `audit_screen_health(routes:)` sweep.

- Real phones (2026-10-12), checked on a physical Android phone (TFY-LX1):
  the `native_*` tools over `adb`, the `• Device:` line (asleep/locked), the
  adb forward remade and a direct connection from logcat after `flutter run`
  and the adb server were killed (the app kept its state), the SDK's
  keep-awake. `flutterpilot doctor` lists plugged-in phones. On a physical
  iPhone (iPhone 15 Pro Max, iOS 27): `launch_app` (signed with a personal
  team via `FLUTTER_XCODE_DEVELOPMENT_TEAM`), taps, `native_open_app`
  (`devicectl device process launch`), the lock state, and the crash report
  of a SIGABRT fetched from the phone (`devicectl … systemCrashLogs`). idb
  cannot drive a physical iPhone, so the other `native_*` tools stay hidden
  there.

**Still open:**

1. `launch_app` on Windows and Linux desktops
   (the server's launcher and CLI unit tests do run on Windows in CI).
2. On a real app, 1.4 s frames after two hours hidden were seen once and
   not reproduced; `flutterpilot_run.prev.log` now survives a relaunch, and
   `profile_action` on the slow app is the next step if it returns.
3. Whether the schema `exec_sql_query` now gives up front (no `sql`, and a
   table's columns on its first read) ends the first-guess failures (6 of
   39 before): read `flutterpilot stats` after some use.
4. An `audit_screen_health(routes:)` sweep that finds something has only
   been seen through the single-screen report it shares its code with.

## Where things are

- `docs/field-test-findings.md` — every tool observation (88 rows), latency.
- `../hn_reader` — field-test app. It **intentionally** keeps a layout bug:
  the story subtitle `Row` in `lib/ui/story_tile.dart` overflows at 1.6× text
  scale (used to test overflow detection) — don't "fix" it without adding
  another known defect.
- `../pos_lab` — Windows field-test app for §11 (scenarios with databases
  in `flutterpilot/scenarios/`). Launch with
  `flutter run -d windows --vmservice-out-file=.dart_tool/flutterpilot_vm_uri`.
- `packages/fp_server/tool/e2e_test.dart` — the gate.
- `packages/fp_server/tool/fp_bridge.dart` — shell driver.

## Definition of done for any roadmap item

- Proven on a real app through the MCP tools, not only unit tests.
- A check in `e2e_test.dart` if it's user-visible.
- Honest responses (errors say why and what to do next), small outputs.
- All packages analyze clean, all tests pass, `TOOLS.generated.md` regenerated
  (`dart run packages/fp_server/tool/generate_tools_doc.dart`).
