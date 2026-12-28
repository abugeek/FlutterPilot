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

## Record while driving

With an active writer session, add the same option to successive calls or
a whole plan. Only record tools supported by `execute_action_chain`.

```sh
fp session --record-flow saved call tap_widget '{"key":"Saved"}'
fp session --record-flow saved call assert_widget '{"text":"No saved stories yet","exact":true}'
fp flows flutterpilot/flows/saved.json
```

The recorder checks the whole plan before running it. It refuses
`enter_text`, `press_key` and `fill_form` because it cannot tell which
values go to obscured fields. Add synthetic inputs by hand for replay.
Omit screenshots and ephemeral refs. Other successful calls append their
arguments verbatim, which may include URLs and mock bodies. Use test data,
record sequentially and review the file before checking it in.

## What a run guarantees

- Requires a current fp_sdk and resolved packages. Run `flutter pub get`
  after dependency changes. Keep source fixed during a run.
  The default target is `lib/main.dart`. For another target or defines,
  use a plain debug command in `flutterpilot/launch.json` such as
  `{"command":["flutter","run","-d","${device}","-t","lib/dev.dart","--dart-define=STORE=East"]}`.
  Flows refuse scripts and unsupported build options.
- Flutter assembles once per command. A bounded queue starts a fresh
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
