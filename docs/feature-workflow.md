# Verify and repair a Flutter feature

Start in a Flutter app with the current SDK and a running debug build. Use test
data. A plan can type, tap, submit forms and change app state. Inspect it first.
A live check needs a writer session on the intended app. Context and notes work
offline.

```sh
fp feature context --focus lib/pages/conversion_page.dart --json
fp session start --local /path/to/FlutterPilot
fp session call get_app_summary
fp feature preflight plan.json --json
fp feature run plan.json --json
fp feature show RUN_ID
fp session stop
```

Use the CLI and server from the same checkout. If your app started without the
SDK, run `fp init` and rebuild. The session can also start the app with
`fp session call launch_app`. See [session setup](session-workflows.md).
The [working ConverterNOW plan](fixtures/length-feature.json) starts on the
English Length page. Adapt the selectors and expected values to your app.

## Define a real outcome

```json
{
  "id": "edit-name",
  "brief": "Show the saved name when the profile is reopened.",
  "focus": "lib/profile.dart",
  "references": ["displayName"],
  "cases": [{
    "name": "Reopen after saving",
    "steps": [
      {"tool": "enter_text", "arguments": {"key":"displayName", "text":"Ada"}},
      {"tool": "tap_widget", "arguments": {"key":"Save"}},
      {"tool": "tap_widget", "arguments": {"key":"Edit profile"}},
      {"tool": "assert_widget", "arguments": {"key":"displayName", "text":"Ada", "exact":true}}
    ],
    "review": true
  }],
  "visual": {"preview":true, "viewports":["390x810","1180x800"]}
}
```

Preflight checks the plan, tool availability, app identity and current
references on the writer session. It acquires the writer lease without
editing code or running the steps. Its result says nothing about whether
the feature works. Put new controls in the steps and leave them out of
`references`. In a history list, `{"key":"history.output.0","text":"2.5 km","exact":true}`
checks a specific row if the key is on the plain Text itself. Keyed editing
fields still check their live values. A matching label elsewhere cannot pass.

Each [fixture](fixtures/README.md) case and optional retry must end with a
specific assertion. A check of the field after reopening tests persistence
within the session. To check disk persistence, close the app, reopen the same
test account in a fresh process, then run a separate plan that reads the saved
value before writing anything. The [pilot report](feature-pilot-results.md)
shows a bug that only appeared on restart. Set `review` on a case to
audit its temporary screen before restoring test settings. The final visual
audit runs after cleanup. Only choose viewports the target can actually
render. For phone widths on Windows, resize a desktop app that permits them.

* `references` takes up to four keys visible **before** editing. It collects
  debug creation sites and style evidence for the builder.
* `visual.pairs` compares visible controls on the final screen. For example
  `[{"reference":"city","target":"country","checks":["padding","typography"]}]`.
  Other checks are `fill`, `radius` and `size`. Compare controls with the same
  role and state. Missing evidence blocks success.
* `visual.designSpec` accepts explicit lists of approved `spacing`, `radii`,
  `fontSizes` and hex `colors`. Only supply a design system that applies across
  the audited screen. Overflow, clipped controls, cramped scrollables, small
  targets, missing labels, low contrast and design violations block a pass.
  Grid, color scheme, truncation, occlusion and reading order hints call for
  judgment. No automated score can establish that a design feels good.
* Add `"performance":{"minFrames":60,"maxJankPercent":5}` to a separate
  **profile** run on representative hardware. The measurement resets before
  the cases and uses a rolling window of at most 120 frames. A short sample,
  missing counters or debug build cannot pass. Profile runs cannot edit.
* Inspect preview IDs with `fp session artifact ID --json` in the same session.
  Run reports live under `.dart_tool/flutterpilot/features/`. They can include
  app text, errors, source locations and reviewer feedback. Keep them private.

## Reuse project knowledge

```sh
fp feature remember form-layout --kind pattern --scope lib/profile.dart --note "Use AccountForm for editable profile fields."
fp feature context --focus lib/profile.dart --changed lib/profile.dart
fp feature forget form-layout
```

The bounded Dart scan ranks nearby styles, components and navigation patterns.
It follows source dependencies to suggest affected screens and tests. Treat
these as leads. Dynamic routing, generated code and incomplete scans reduce
coverage. By default Git supplies changed paths. Repeat `--changed` for
explicit paths. `--tests affected` runs identified unit and widget tests,
falling back to the full suite for missing, uncertain or excessive matches.
`--tests all` always runs `flutter test --no-pub`. Use `--analyze` for
`dart analyze lib`. Both execute local project tooling. Neither replaces
integration or platform tests.

The project can hold 64 notes of up to 600 characters and 20 recent result
summaries. Use `decision`, `pattern` or `pitfall`. Up to eight fresh notes go
to a role. Changing a scoped file makes its note stale. Record it again to
confirm the new revision. Keep secrets and customer data out of notes.

## Delegate with explicit limits

```sh
fp feature run plan.json --team /trusted/team.json --apply --implement --repairs 1 --tests affected --analyze --json
```

A team file maps roles to local argv arrays. Each program runs in the app
directory **with your user privileges**. Review it separately. No executable
comes from the plan. Adapters can transmit data or change files themselves.
Use only trusted programs and an isolated app checkout. The optional
[Codex adapter](../tool/feature_team/README.md) uses a signed-in CLI.

```json
{
  "builder": ["python", "/trusted/builder.py"],
  "design": ["python", "/trusted/reviewer.py"],
  "testing": ["python", "/trusted/reviewer.py"]
}
```

* The default checks the existing implementation. A team without `--apply`
  can review only. With `--apply` a builder may propose a repair after a
  confirmed failure. Add `--implement` to build before the first check.
  `--repairs` allows zero to three additional proposals, one by default.
  Repeated failures stop the loop. A failed action sequence requires
  `--repeat-cases` for another attempt. Use it only with disposable, repeatable
  data. It cannot undo app changes or external side effects.
* Each adapter reads one UTF-8 JSON object on stdin, including `version` (1),
  `role`, instructions, brief, criteria names, project context and references.
  A repair sees the previous attempt. The optional `design`, `testing` and
  `performance` reviewers run independently on the same observations and
  quality results. All must approve. Return one JSON object on stdout within
  `--timeout` seconds per command (180 by default). The limits are 1 MiB
  input and 512 KiB output.
* Reviewers return `{"passed":false,"findings":["Name field clips at 390 dp"]}`.
  A builder returns `{"edits":[{"path":"lib/profile.dart","before":"...","after":"..."}]}`.
  Each of 1–24 literal replacements must match once. Use `null` for the
  previous content of a new file in an existing lib directory. Link traversal,
  paths outside lib, .g.dart and .freezed.dart files are rejected. Hot reload
  cannot apply native, asset or startup changes. Rebuild those separately.

## Recover safely

A nonzero exit means failed or incomplete verification. Check the report,
worktree and app before acting. On a normal failure FlutterPilot tries to
restore the original bytes of its own edits, including preexisting local
changes. It leaves externally modified files alone and reports conflicts.
Rollback does not revert app data. A hard process exit can leave changes on
disk. Keep your own source checkpoint before delegating.

After an interrupted run, an uncertain app response or an unconfirmed rollback,
inspect `fp feature show RUN_ID` and the live app. Reconnect or reload the
correct app if needed. `fp feature acknowledge RUN_ID` clears the pending marker
without replaying any actions. A different app instance or lost writer lease
blocks further probes.

See the [live pilot results](feature-pilot-results.md) and the [public app study](../tool/feature_bench/README.md) for the distinction
between checking one implementation and measuring agent success.
