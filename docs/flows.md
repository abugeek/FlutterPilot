# Replay saved UI checks

Run `fp flows` in the Flutter project. It reads `flutterpilot/flows/*.json` in
filename order and uses two workers. Pass `--workers 1` for serial execution or
`--workers 3` for more concurrency. To repeat one case, pass its path. Paths are
relative to the shell. As with `fp smoke`, use `--local CHECKOUT` for development
or `--server PATH` for a specific server.

A file can be an `fp session plan` array or an object like this one.
Include at least one explicit `assert_widget`. A successful tap alone does
not verify the feature.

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

Both setup fields are optional. This example reads
`flutterpilot/scenarios/empty.json` before the first request.

```json
{"mocks":[{"urlPattern":"/topstories.json","statusCode":200,"body":"[]"}]}
```

Use the `mocks` and `channelMocks` from a scenario. Navigate in steps.
For a DB dump, preferences, state restoration or verification evidence,
use the regular scenario and feature workflow. For a layout and accessibility
sweep, use `fp smoke`.

## Check after edits

Run `fp check` to replay every saved flow, even with no app open. It also
hot reloads the live app if available. Without saved flows the check
requires a live app. Exit 1 means a failure or incomplete check.

`fp check --install` adds a Stop hook for Claude Code or Codex. Trust it
in Codex with `/hooks`. Changed Dart files under the app's or local packages'
`lib/` trigger it. It stays silent on unchanged turns and success. On failure
it exits 2 and sends the first failure as soon as it arrives, up to three
continuations. Run `fp check` manually after editing only fixtures or assets.

Up to three private test shells and a Dart compiler stay warm per project
for three idle minutes. Stop them with `fp check --stop`. Dart edits use a
full restart kernel. Each flow gets a new isolate, fresh home, preferences,
database and mocks. The next app waits while the guard removes the previous
data. Workers retire after twelve flows. Changes to project assets, pubspec,
package resolution, native files or launch configuration trigger assembly.
Keep the checkout fixed during replay. Use `fp flows` for fresh processes,
particularly with native global state or custom storage.

Failed cases run first next time, followed by flows with keys, text or
routes found as string literals in edited files. This is an ordering hint.
Every other case still runs. Check the
reported step and JSON line, any Dart location from the SDK and the
screenshot in `flutterpilot/reports/`. A compiler failure prevents replay
and has no screenshot.

## Record while driving

Add `saveFlow: "search"` to `execute_action_chain` with an `assert_widget`.
The server saves the successful in-app chain to a new file. Include
`scenario: "local"` if replay needs an existing mocks-only scenario at startup.
This selects the scenario for replay only. Run `fp check` to verify that the
steps work from startup. For a generated Dart integration test use
`generate_test(start: true)` before driving and `generate_test(name: "search")`
afterwards.

With an active writer session, add the same option to successive calls or
a whole plan. Only record tools supported by `execute_action_chain`.

```sh
fp session --record-flow saved call tap_widget '{"key":"Saved"}'
fp session --record-flow saved call assert_widget '{"text":"No saved stories yet","exact":true}'
fp flows flutterpilot/flows/saved.json
```

Use synthetic data only. Simple `enter_text` steps require approval from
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
- For `fp flows`, Flutter assembles once per command. A bounded queue starts a fresh
  Flutter test shell per file from the same snapshot without hot reload.
  Workers keep the shell's default 800×600 viewport. Phone resizing
  requires an interactive launch with the expression compiler.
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
