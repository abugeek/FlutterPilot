# Replay saved UI checks

Run `fp flows` in the Flutter project. It reads `flutterpilot/flows/*.json` in
filename order and uses two workers. Pass `--workers 1` for serial execution or
`--workers 3` for more concurrency. To repeat one case, pass its path. Paths are
relative to the shell. As with `fp smoke`, use `--local CHECKOUT` for development
or `--server PATH` for a specific server. Automatic discovery rejects linked
JSON files. Use regular files and keep report and recording directories
inside the project without symbolic links.

A file can be an `fp session plan` array or an object like this one.
Include at least one explicit `assert_widget`. A successful tap alone does
not verify the feature. Put every parameter under `arguments`. Use
`asserts` on its own for a batch. Check a field's text and enabled state
in separate assertions. Pair `type` with `count` in a separate check.

```json
{
  "scenario": "empty",
  "clock": "2026-01-01T12:00:00Z",
  "steps": [
    {"tool":"tap_widget","arguments":{"key":"Saved"}},
    {"tool":"wait_for","arguments":{"key":"No saved stories yet"}},
    {"tool":"assert_widget","arguments":{"text":"No saved stories yet","exact":true}}
  ]
}
```

All setup fields are optional. Add `"windowSize": "800x600"` at the top level
to keep the old shell layout. Both `fp check` and `fp flows` now default to
390×844, including for older files. For a bare array, wrap it as
`{"windowSize":"800x600","steps":[...]}`. No file is migrated. Previously
passing cases may expose overflows or need to scroll to a control.

This example reads
`flutterpilot/scenarios/empty.json` before the first request.

```json
{"mocks":[{"urlPattern":"/topstories.json","statusCode":200,"body":"[]"}]}
```

Use `urlPattern` with optional integer `statusCode` and `delayMs`, string
`body` and `error` (`timeout` or `connection`). Platform `channelMocks` use
`channel`, `method`, `result`, `errorCode` and `errorMessage`. Unknown mock
fields fail setup. Navigate in steps.
For a DB dump, preferences, state restoration or verification evidence,
use the regular scenario and feature workflow. For a layout and accessibility
sweep, use `fp smoke`.

## Check after edits

Run `fp check` to check saved flows, even with no app open. It also
hot reloads the live app if available. Without saved flows the check
requires a live app. Exit 1 means a failure or incomplete check.
The first check runs every saved flow. After an edit, a line such as
`3 run, 6 unaffected` distinguishes replays from previously passing cases.
Run `fp check --all` to force every replay and disable shared-start blocking.
`fp flows` still uses fresh processes for every case.

The guard compiles changed code before selection. A pass can be reused
only for edits confined to typed function or method bodies which the Dart
VM reported as uncompiled in **every** observed isolate. The comparison
retains other code, including signatures, overrides, constructors,
initializers, defaults and constants. A missing report, a short-lived
isolate, a failing check or an unsupported probe leaves the case eligible
for replay. Changes to fixtures, dependencies, assets and configuration
invalidate all cases. Coverage and source fingerprints live under
`.dart_tool/flutterpilot/`. Keep source, package resolution and external
inputs fixed during a run. Timing, clocks and data outside the fixture
can vary independently of edits. Use `--all` for that kind of test.

A live reload needs a structured `clean` verdict. An unverified reload or
one from a server that omits the verdict counts as incomplete.

`fp check --install` adds a Stop hook for Claude Code or Codex. Trust it
in Codex with `/hooks`. Changed Dart files under the app's or local packages'
`lib/`, saved flows, scenarios, launch configuration, package specifications
and declared assets trigger it. It stays silent on unchanged turns and success. On failure
it exits 2 and sends the first failure as soon as it arrives, up to three
continuations.
With the Riverpod plugin a failure also names an error the app caught and
kept in its state, with the line that threw it.

The guard keeps one shell and a Dart compiler for three idle minutes.
Up to two extra shells retire after 15 idle seconds. Use `fp check --stop`
to release all workers. Each replay gets a fresh isolate, home, preferences,
database and mocks. Workers retire after twelve flows.

After a stop, the next check can reuse Flutter's last bundle under
`.dart_tool/flutterpilot/`. A manifest fingerprints the build command,
environment, project inputs, Flutter dependencies and bundle contents.
Dart-only edits can use the validated kernel as compiler input. The guard
recompiles the changes before launching. Other changes require assembly.
Keep packages resolved and the checkout fixed during a run.

Previous failures run first. Other hints include literals in edited code
and files the last successful replay executed. The first error includes
its cause when available. Repeats point to the first flow. Screenshots go
under `flutterpilot/reports/`. A compile failure prevents replay.

When retrying known failures without a Dart edit, if two checks hit the
same Dart error at the same initial `wait_for`,
`fp check` can mark remaining cases with that exact wait, fixed clock,
mocks and size **BLOCKED**. Those cases did not run. The command exits 1.
Use `fp flows` to execute each file independently in a fresh process.

A headless wait can stop early after an exception or a Riverpod error
with no observed timer, loading indicator or scheduled frame. A real HTTP
request through the SDK disables this shortcut for the isolate because
response completion is unknown. Missing text alone does not shorten the
wait. An early stop is a hint. Native work, other isolates and custom
clients can escape observation.

## Find regression cases

Run `fp explore` in a trusted test app. For network data, pass the name
of a mocks-only scenario, for example `fp explore --scenario local`.
The same HTTP guard and isolation limits described below apply from
startup. The explorer can press any visible button, including Submit.
Use only apps whose requests go through that guard. Never point other
clients, background isolates or native code at real services.

For a quick search after a Dart edit, use `fp explore --changed` (40 seconds
after building, adjustable with `--seconds`). Use the same `--scenario` as
the flows. It tries compatible saved paths whose coverage includes edited
files and prioritizes controls created there. Unsupported actions and
unmatched fixtures can limit that search. The report lists attempts.
Use synthetic inputs as for regular exploration.

A successful full check, a successful check with replays, or a regular
exploration build keeps one reference kernel under `.dart_tool/flutterpilot/`.
Changed exploration compares reproduced errors and overflows by driving
the same path twice against that earlier kernel with the same mocks.
It reports two clean reference runs, an earlier failure, or unknown origin.
An earlier failure counts even if its line or message changed. An absent
or incompatible baseline, changed assets, blocked HTTP or an incomplete
comparison cannot establish a regression. The comparison describes the
observed runs only. Confirmed findings still create regression cases
and exit 1, including previously observed issues.

For a first set of passing regression checks, run `fp explore --save-flows`.
Use synthetic data. The explorer tries short paths of up to five taps
and checks up to three exact labels that appeared at the destination.
It skips input fields, button captions, numbers and common transient text.
It saves a `journey-*.json` only after the same actions and assertions
pass in three more fresh apps. Existing files are never overwritten.
Review the saved text for sensitive or changing content. A repeatable
result can still be wrong for the product.

If HTTP requests lack mocks, look beside `report.txt` for
`mock-template.json`. It groups requests by method, path depth and whether
there is a query. It omits actual URLs and payloads. Replace the placeholders
with URL substrings, status codes and synthetic response bodies. Split
entries if different URLs have the same shape. Save the result as
`flutterpilot/scenarios/local.json` or merge its mocks into an existing
scenario. Wire `DioPilotInterceptor` and rerun
`fp explore --save-flows --scenario local`. Each saved flow refers to
the scenario by name. Other HTTP clients still need app-side fakes.

Run `fp flows flutterpilot/flows/journey-*.json` in a shell that expands
wildcards to check only the passing journeys. The separate `explore-*.json`
cases reproduce existing failures and can fail until you fix the app.

The defaults are `--workers 3 --seconds 120 --seed 1`. The budget covers
search and confirmation after building. `--save-flows` adds up to half as long
again for its replays, until five journeys are saved. Every attempt uses a new headless
process and data directory. It lays out the render tree and MediaQuery at
390×844, with landscape and large-text probes. The engine's raw FlutterView
metrics remain those of the shell. The seed shuffles candidate actions.
With several workers, the first to finish can add more actions. Timing
and app data can change the paths tried before the cutoff.

The report under `flutterpilot/reports/` lists observed controls and
untried ones. It cannot count controls on screens it never saw. The search
tries paths up to seven steps, including filling fields together before
tapping a button and swiping keyed drag handlers. For each source location
and cause, it tries shorter subsequences in order of length for up to
three steps. On longer paths it tries removing one step at a time.
It saves a case only after two
more independent reproductions. The screenshot for a hang precedes the
action. A spinner lasting ten seconds or a forward button with no visible
effect for two seconds is an observation, not proof of intent.

Each generated `flutterpilot/flows/explore-*.json` ends with the flow-only
check `{"tool":"assert_recovered","arguments":{"kind":"overflow"}}` (kind varies) in place of `assert_widget`. Run `fp flows` after a
fix. The check repeats the probes without relying on the old line number.
Missing targets, unmocked HTTP or another detected failure can still fail
the flow. Keep reports local and review selectors before sharing a flow.

Exit 1 means confirmed findings. Exit 2 indicates an inconclusive run
such as missing mocks, incomplete attempts, an unconfirmed candidate or
zero verified journeys when `--save-flows` was requested. Exit 0 means no
confirmed findings in the coverage reported.

## Record while driving

Use a trusted test app with synthetic data. Before editing, exercise one
nearby transaction that should stay the same. Finish with an explicit
`assert_widget`. For example, add an item, pay, then assert the receipt.
Edit the code and call `hot_reload`. Check the new behavior in one call.

```json
{
  "name": "execute_action_chain",
  "arguments": {
    "saveFlow": "wrap",
    "includePrevious": true,
    "steps": [
      {"tool":"tap_widget","arguments":{"key":"Wrap order"}},
      {"tool":"assert_widget","arguments":{"text":"Wrapped 2 pears","exact":true}}
    ]
  }
}
```

With a checked journey before the reload, this saves `wrap-before.json`
and `wrap.json`. A normal reload preserves state, so the second flow includes
the entire first journey. After a restart, supply the setup again. If you
already drove and asserted both outcomes, use `steps: []` with the two options
above. Omit `includePrevious` to save just one self-contained chain.
Use a new name each time. Select an existing mocks-only scenario with
`scenario: "local"` for replay only.

Each candidate must pass twice in fresh headless apps on the current disk
code, with the isolation limits below. No replay runs on your live device.
Run `fp check` to include older flows. Passing proves only the assertions you
supplied. Never assert an existing bug as desired behavior.

History stays in this MCP session’s memory for up to 80 simple steps. Use
stable keys and public labels from Dart strings in `lib/` or small counts.
For `enter_text`, use 1–3 digits, `sample`, `demo` or `test` in an SDK-approved
field. Dynamic labels, localized strings and compound actions can be refused.
After a failed or unsupported action, restart and drive the journey again.
Switching devices or successfully saving clears the history.

If an exact text assertion fails, look for the step, old text and a possible
replacement on screen. For a single public label with only a case or small
number change, the failure can offer `fp flows --accept` with the exact
arguments. Review the change against the request first. Only that command
updates the assertion, after two fresh passes and a check that the original
file is unchanged. For ambiguous screens, fields or compound assertions,
review the file manually.

For a generated Dart integration test use
`generate_test(start: true)` before driving and `generate_test(name: "search")`
afterwards. For a simple chain, `exportAsTest: true` writes a **new** Dart
file inside the app. Set `testFilePath` to override the default under
`integration_test/`. The export refuses steps it cannot translate. Review
the finders before running the file, as key selectors become `find.byKey`.
A successful export does not run the generated test.

With an active writer session, add the same option to successive calls or
a whole plan. Only record tools supported by `execute_action_chain`.

```sh
fp session --record-flow saved call tap_widget '{"key":"Saved"}'
fp session --record-flow saved call assert_widget '{"text":"No saved stories yet","exact":true}'
fp flows flutterpilot/flows/saved.json
```

Use synthetic data only. `enter_text` replaces the complete field value.
`clearFirst: false` is refused because the SDK would still replace the value.
Simple `enter_text` steps require approval from
the running SDK for **every** edited field. It refuses obscured,
credential-named and unidentified inputs. Use `press_key` for Enter, Tab
or Escape. Character keys, forms and ephemeral refs are excluded. The CLI
can append setup steps separately. Keep typing in a plain in-app chain.
A refusal after dispatch means the app may already have changed.
Review the file before committing. Selectors, assertions, routes and mock
bodies can contain data the SDK cannot classify.

## What a run guarantees

- Requires a current fp_sdk and resolved packages. Run `flutter pub get`
  after dependency changes. Keep source fixed during a run.
  The default target is `lib/main.dart`. For another target or defines,
  use a plain debug command in `flutterpilot/launch.json` such as
  `{"command":["flutter","run","-d","${device}","-t","lib/dev.dart","--dart-define=STORE=East"]}`.
  Flows refuse scripts and unsupported build options.
- `fp flows` validates or assembles one bundle. A bounded queue starts a fresh
  Flutter test shell per file from the same snapshot without hot reload.
  The render tree and root MediaQuery use the flow size. Code that reads
  FlutterView directly still sees the underlying test shell.
  Each has temporary home, temp and plugin data directories. This does
  not sandbox native code, arbitrary files or shared external services.
- A wired DioPilotInterceptor serves the mocks. Unmatched HTTP reaching
  the SDK's dart:io wrapper is blocked and fails the flow, even if the app
  catches it. Native clients, raw sockets, other isolates and replacement
  HTTP overrides can bypass that wrapper.
- The UTC clock fixes `package:clock` reads in the app zone. Timers,
  animations and `DateTime.now()` still run normally. Wait for UI conditions.
- A failed or incomplete chain, unavailable error check or SDK error
  (including an overflow) fails the run with exit 1. Look for a 1-based
  step and a screenshot under `flutterpilot/reports/` when available.
  These can contain app data. Errors after the last check can be missed.
  If an action starts background work, use `wait_for` on its completion
  signal before the final assertion. Even `--all` stops at the end of the flow.
