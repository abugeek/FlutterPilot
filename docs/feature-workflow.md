# Verify and repair a Flutter feature

Start in a Flutter app with the current SDK and a running debug build. Use test
data. A plan can type, tap, submit forms and change app state. Inspect it first.
A live check needs a writer session on the intended app. Context and notes work
offline.

```sh
fp feature context --focus lib/pages/conversion_page.dart --json
fp feature brief plan.json --json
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

## Prepare the first edit

Run `fp feature brief plan.json --json` with a validated feature plan, for
example the [Notive folder plan](fixtures/notive-folder-plan.json). This
offline command reads the plan and project. It starts no agents, writes no
edits and executes no test steps. Its `ok` means the brief was prepared.
Use `fp feature preflight plan.json --json` with one running writer to add
the current screen width, keyboard limits and measured accessibility
and layout issues. Open the most informative starting state that still
allows the plan to run. For example, with a query in a search field an
audit can measure the clear icon that disappears when the field is empty.
Preflight does not enter data, replay steps, resize the app or take previews.
Restart older session workers to enable the measurement.

`fp feature run --apply --implement` prepares the first builder request
automatically. The preparation includes the following information.

* `preparation.transitions` summarizes the actions and checks in each
  phase in order, including retry phases. For example, `edit → disabled`
  followed by `edit → check → enabled` means the control needs to rebuild
  when the input changes. The summary omits typed and expected text.
  Long sequences keep their first four events and the final event.
* `preparation.surfaces` combines Flutter widget calls in the focus file,
  planned actions and terms in the brief. `beforeCoding` suggests relevant
  checks for forms, dialogs, filtering, navigation, lists, grids and async
  states. For network flows, consider errors, stale results and recovery.
  Only the declared cases actually run.
* `existingLayoutRisks` locates possible constraint, text, theme and label
  issues in the current code, before any proposal exists. A single indexed
  focus file under `lib/` up to 256 KiB is eligible. This static scan cannot
  resolve every wrapper or predict runtime layout. It uses the narrowest
  requested width or the current viewport when available. For a live,
  unresized screen it also compares fixed column content with the current
  keyboard top. These are predictions. The actual checks still decide
  whether the feature passes.
* `actionRisks` flags up to three kinds of controls in the focus file that
  may be missing from the opening screen. It checks conditional icon
  buttons with inherited colors, checked or toggled semantics that rely
  on a child for their name, and tap handlers with a small fixed-size
  child. For a padded icon, the estimate includes only literal padding
  inside the tap handler. A switched icon can temporarily share space
  with outgoing children. A parent constraint, theme or child label
  can resolve the risk. Check repeated sites in `alsoAtLines`.
* `screenReview` reports up to five kinds of existing issues, with a
  count, one source location and numeric measurements when available.
  It excludes screen text, logs and screenshots. It normally skips
  advisories unless promoted by `visual.failOn`. When inspecting an
  opening screen at 2× it also includes relevant layout advisories,
  marked `advisory`. A missing or incomplete review is unknown.
  Even a complete one covers only the opening state and audited sizes.
  For multiple sessions see each entry in `targets`. The run reuses the
  style audit when active. With `learn: "off"` implementation still takes
  an opening measurement. Verification without a builder does not add
  this step. Existing issues still count at every final checkpoint.
  See the [Android action study](action-review-study.md) for examples.
* The first builder sees a focused `context` with nearby components,
  theme references, named tokens, repeated role conventions and relevant
  route examples. Explicit design requirements and measured styles retain
  priority. The full index still drives impact analysis, verification,
  reviews and repairs. Use `fp feature context` for the broader survey.

### Check the page behind a sheet

When the plan requests `largeText` globally or at a checkpoint,
`--apply --implement` measures the original screen again at 2× before
calling the builder. It runs no case steps and captures no previews.
The worker checks the viewport, insets, scale and restoration. An
incomplete scale check stops implementation before editing. A real
overflow can appear in Flutter's error history before the first reload.

`screenReview.largeTextChanges` contains up to five new or changed
finding summaries compared with the opening scale. Counts can go down
when fewer controls fit. The measurements describe the original page.
They do not change the verdict for a later sheet. To verify the
underlying page after editing, put an assertion and visual checkpoint
on a visible opening control before the first tap. See the
[Notive and Streak trials](opening-review-study.md).

### Review the layout before coding

To use a separate layout proposal and critique, register both optional
roles alongside `builder` in a [trusted team file](../tool/feature_team/README.md).
Use this for a complex screen when the added cost is worthwhile.

`layout` proposes three short strings named `hierarchy`, `responsive`
and `states`, each at most 600 characters. A separate `critique` invocation
assesses this proposal against the brief, transitions, constraints and
available design evidence. It returns `passed` and `findings`. A rejection
allows one revision and a fresh critique. Two rejections stop the run with
zero implementation attempts. Each step rechecks the source revision.
The runner gives the approved proposal to the builder and any post-edit
design reviewer as `approvedLayout`. The reviewers still inspect the
implemented UI after the edit.

This review requires `--apply --implement`. It can add two or four model
calls. `--agent-stats` includes them in total usage and counts them in
`layoutCalls`. `layoutReviews` records the critiques. Approval does not
prove that the implementation works or grant permission to modify files.
As with other team commands, use trusted adapters. A third-party executable
runs with your privileges.

## Find local design examples

Run `fp feature context --focus lib/views/new_view.dart --json` before
building a screen. An existing file, an unambiguous declaration or the
intended path for a new file can guide the search. A proposed path can
supply a folder even when the impact analysis cannot find the new file.
This runs offline as part of the normal source index.

Read `design.components` for existing widgets to reuse. Components used
in the focus file come first, then those used in its directory, then
project-wide choices. Their examples follow the same order. Counts still
cover the project. Check the example and declaration before importing.

`design.conventions` shows up to five repeated choices for specific
widget roles. For example, the following entries describe section labels
and the gap below them in Notive.

```json
[
  {"role":"Column.firstText","value":"14sp w500","scope":"file","matches":3,"observed":3,"files":1,"at":"lib/widgets/dialogs/create_folder_dialog.dart:214"},
  {"role":"Column.afterFirstText","value":"8dp","scope":"file","matches":3,"observed":3,"files":1,"at":"lib/widgets/dialogs/create_folder_dialog.dart:220"}
]
```

`firstText` means a styled `Text` as the first direct child of a literal
list. `afterFirstText` measures the next empty `SizedBox` on the main
axis. Other examples include title and subtitle typography, named
`colorScheme` roles, icon sizes, insets in left/top/right/bottom order,
spacing and corner radii. A text size and weight describe only those
properties. Check the actual theme for the remaining style.

* The closest useful scope wins. A value needs at least three observations
  and 75% agreement. Folder examples must match in at least two files,
  and app examples in at least three. A conflicting local observation
  prevents borrowing the broader rule. With a focus, an app-wide example
  must also have evidence in that directory.
* Counts cover recognized explicit slots. Unsupported values at a sampled
  slot count against agreement. Missing slots, custom builders, inherited
  styles and dynamic child lists may be invisible. This is a lexical
  survey. It cannot resolve every import or tell whether two labels
  perform the same job. If there is too little evidence, the field is
  omitted.
* Planner, builder and review requests get the examples in
  `context.design.conventions`. The workflow keeps the pre-edit examples
  and locations through repairs. Explicit `visual.designSpec` categories
  suppress corresponding suggestions. The brief and measured references
  take priority. A mismatch alone never rejects a change.

Use the [held-out results](feature-pilot-results.md#learning-from-nearby-screens)
to see where this worked and where another screen made a different choice.

## Generate a plan

Use a short criteria file to describe what a user does and what should appear.
For instance, this app has an editor, a Save button and a label with the key
`savedTitle` on the notes screen. In a fresh test account, choose a distinctive
value that was absent before the test.

```json
{
  "id": "note-title",
  "brief": "Keep the saved title after closing and reopening the app.",
  "criteria": [{
    "name": "The latest title survives a restart",
    "actions": [
      {"enter":"title", "text":"Cedar 417"},
      {"tap":"Save"}
    ],
    "expect": {"key":"savedTitle", "text":"Cedar 417"},
    "reopen": [{"route":"/notes"}]
  }]
}
```

```sh
fp feature plan criteria.json --out plan.json
fp feature preflight plan.json --json
fp feature run plan.json --restart --json
```

Plan generation runs offline when the input contains `criteria`. It needs
neither a model nor a running app. Output goes to stdout by default. The
`--out` flag creates a new file and refuses to overwrite an existing one.
Review it before running. The example [history criteria](fixtures/history-criteria.json)
target the [diagnostic implementation](feature-pilot-results.md) of ConverterNOW,
which adds controls absent from the unmodified public app.

* Specify 1–12 criteria. Each has a distinct name, up to 30 actions and a
  nonempty exact keyed text expectation. Use `tap`, `wait`, `route` or `enter`
  with `text`. The compiler waits for the target and asserts the value. Use
  a hand-authored plan for counts, gestures, mocks and more complex checks.
* Omit `reopen` or use null to check only the first process. An array, even
  an empty one, requests a second check in a fresh process. An empty array
  means the value is on the startup screen. Readback allows only routes,
  waits and taps. A tap can still mutate data. Choose controls that open the
  stored record and never tap Save again. All ordinary cases run first, then
  all reopen cases run in order after **one** restart. Ensure the earlier
  values still exist when later cases finish.
* For agent-generated criteria, omit `criteria` and provide `id` and `brief`,
  optionally `focus`, `references` and `visual`. Run
  `fp feature plan brief.json --team /trusted/team.json --out plan.json`.
  Only the `planner` role runs. It receives project context and fresh notes
  and must return `{"criteria":[…]}`. The CLI validates and compiles the
  answer. No builder or reviewer runs during planning. See the
  [team adapter](../tool/feature_team/README.md) for permissions and costs.

### What the restart proves

Preflight acquires the writer and checks eligibility without stopping the app.
Run with `--restart` only on disposable app data and with permission to
close the current app. Use the same build of the CLI and server. The target
must be a native debug build of `lib/main.dart` in the selected project, with
the normal Flutter launch command and no custom launch.json. For a mobile
target, start it with `launch_app(device: …)` in that session so the server
can verify the serial against the original launch. The built-in launcher
uses the default Flutter build settings. Avoid custom flavors and defines.

The first pass must satisfy the assertions, visual audit, error scan and
requested local quality checks. The worker then rechecks the writer and
original process, stops that app, rebuilds and verifies a different process
on the same target. It runs the same exact keyed text assertion in the new
process. A manual plan can use `afterRestart` with the original case names
and matching final assertions. Profile checks, setup and retries do not
belong in that phase. The visual audit repeats with the same viewports and
design spec. Pair comparisons apply to the first pass only.

Check `restart` separately in the run result. A missing value fails the
check. A lost device, writer conflict or unconfirmed launch leaves an
incomplete run. The runner does not retry a restart, even with repairs left.
Inspect the current state before proceeding. A pass proves the observation
survived this process replacement. It does not identify the storage backend
or prove which write created a preexisting value.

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
audit its temporary screen before restoring test settings. By default the
final visual audit runs after cleanup. Choose viewports the target can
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

### Review each screen in a flow

An editor can overflow even if the list you return to looks fine. Separate
opening, editing, saving and returning into named cases. End each with
an assertion on a control that identifies that screen. In the existing
plan or criteria file, set the following visual options.

```json
{
  "visual": {
    "checkpoints": true,
    "states": ["largeText"],
    "viewports": ["390x810", "1180x800"],
    "preview": true,
    "failOn": ["textHeight", "narrowText"]
  }
}
```

To try the [ConverterNOW plan](fixtures/category-checkpoints.json), save it
as `plan.json` in the app directory and run `fp feature preflight plan.json --json`
followed by `fp feature run plan.json --json` in a writer session.
Each action runs once per attempt. The host observes the resulting screen
at each size, without resubmitting the form or replaying navigation. The
assertion checks the value at the action's original size. A checkpoint
checks that the same marker is visible in each measured layout. It does
not recheck the value at every size.

* `true` derives the marker from each final assertion's key, target or exact
  label. Choose a stable unique marker. A selector that only matches part
  of the label or one hidden below the fold is insufficient.
* For selected cases or count assertions, give explicit markers instead.
  `"checkpoints":{"Open editor":"titleField"}` checks this intermediate
  case and keeps the normal final review. A retry phase is named with
  the suffix ` (retry)`. A restart checks the matching readback cases.
* To check a different set of layouts for one case, use an object with
  `anchor` and `states` in place of its marker string. The list replaces
  the common states for that case, including on restart readback. A case
  that needs a real keyboard cannot also request resized viewports.
  The [Android plan](fixtures/category-android.json) uses this form so
  only the text entry step requires a real keyboard.

  ```json
  {
    "checkpoints": {
      "Categories": "gridtile-0",
      "Length": "LENGTH.meters",
      "Convert 1500 meters": {
        "anchor": "LENGTH.kilometers",
        "states": ["keyboardOpen", "largeText"]
      }
    },
    "states": ["largeText"]
  }
  ```

* A selected case runs before its setup is undone. The final case owns
  visual pairs, explicit design rules and the learned style comparison.
  Selecting it performs that review once, before cleanup. A plan without
  checkpoints keeps the original behavior.
* Limit each attempt to 12 total samples per process, including the final
  review, and at most four per screen. Profile performance separately.
  With no `states`, the checkpoint checks the current layout. For less
  output set `preview` to false.
* Measured issues allow later functional cases to run. Missing evidence,
  an ambiguous or hidden marker, or unconfirmed restoration stops later
  actions and still attempts cleanup. Inspect the last screen and
  `fp feature show RUN_ID` before acknowledging an incomplete run.
* Read the compact `checkpoints` list for each case's status and sample
  count. Use `phase`, `state` and `viewport` to match findings and previews.
  The saved report includes the scale, insets, marker result and restoration
  status. An earlier error blocks success even if the final screen passes.
* `visual.failOn` promotes selected reported advisory categories to errors.
  Other advisory categories keep their usual severity. Examples include
  `textHeight`, `narrowText`, `smallNavigation`, `fieldAlignment`,
  `clippedText`, `summaryDrift`, `unevenGaps` and `weakHierarchy`. Use a
  current debug SDK. This changes the verdict on findings the audit can
  measure. It cannot prove the absence of all design problems.

For a direct MCP call, use `audit_screen_health` with
`{"condition":"largeText","anchor":"titleField","preview":true}`.
Check `conditions[].anchorVisible`, `incomplete` and `restored`. No field
means there is no proof. The marker itself is omitted from the measurement.

### Check the keyboard and large text

A dialog can pass its layout checks with the keyboard closed and lose its
only action when the user types. On a disposable device, finish your cases
with a focused field and an assertion on its value. Add this to the plan.

```json
{
  "visual": {
    "states": ["keyboardOpen", "largeText"],
    "designSpec": {
      "composition": [
        {"check": "primaryAction", "keys": ["filter.clear"]}
      ]
    }
  }
}
```

Run `fp feature run plan.json --json` with a writer session. The
[ConverterNOW example](fixtures/filter-keyboard.json) assumes the test
dialog is already open with the sample value entered. Replace its keys and
assertion for your app. The state checks themselves never tap or retype.

| Requested states | Measurements |
| --- | --- |
| Omitted | The usual single review |
| `["largeText"]` | Starting layout, then 2× text |
| `["largeText","simulatedKeyboard"]` | Starting layout, 2× text, then a separate bottom inset of one third of the height, capped at 340 dp |
| `["keyboardOpen"]` | Starting layout with a measured system keyboard inset |
| `["keyboardOpen","largeText"]` | Starting scale and 2×, both with the same system inset |

Use a debug build with a Navigator. In a multi-window app the audit targets
the primary Flutter view. A companion window should not supply its tap
targets, contrast samples or screenshot. A conditional review requires
a default view or one unambiguous view. A real keyboard check waits
briefly for a focused editor's keyboard. A hardware keyboard with no system
inset leaves the check incomplete. Desktop simulation measures layout and
hit testing and cannot establish how the Android or iOS keyboard will behave.
Only use `viewports` with the desktop checks. The limit is four state and
viewport combinations, including the starting layout. Run profiling separately.

Each condition captures a half-resolution Flutter preview by default. Set
`"preview": false` for measurements alone. The preview excludes system UI.
Use the measured inset to locate the keyboard. Read `states` for measured
dimensions, scale, inset and restoration. Match `artifacts` and findings by
state and viewport. A design reviewer needs the actual images to critique
them. The Codex adapter requires explicit `--attach-previews` to supply them.
Use synthetic data and keep previews private. Convention learning and
pair comparisons use the starting state.

The compact result includes up to three current runtime errors with their
available source locations. An error observed during a conditional audit
can carry `duringReview` and `viewport`. Check these even when the visible
controls passed. A page under a dialog may still overflow as it resizes.
Reproduce the error with the dialog closed to check its origin.

For one measurement, call `audit_screen_health(condition: "largeText", preview: true)`
on the current screen. The app restores prior overrides even if the audit
throws. Unverified settings, missing requested previews and incomplete
measurements stop automated repair. Check the app before retrying.
A uniquely identified onstage primary button that is entirely clipped
fails with its position. A missing, hidden or ambiguous button remains
unverified. See [field measurements](feature-pilot-results.md#keyboard-and-text-scale-repair-trials).

### Reuse measured repair outcomes

Opt in with `--repair-memory` on `fp feature run`. An offline `fp feature brief` with the same flag reads the counters. A trusted builder still
requires `--team` and `--apply`. The option grants no edit or replay rights.
After an edit to the file identified by a measured failure, the
runner counts predefined source markers added by that edit, such as
`VisualDensity.standard` or `LayoutBuilder`. It compares state measurements
and counts a full pass or a recurrence of the same failure. A changed
keyboard inset or incomplete run contributes nothing.

A field-label repair appears only for a plan that exercises text entry.
General patterns for small tap targets, low contrast and overflows require
at least two verified repairs and more passes than recurrences. These
associations are advisory. They do not authorize automatic changes.

Later opted-in runs receive up to four matching associations with at least
one verified pass in `repairHistory`. A count describes edits that occurred
together. Several changes can contribute to the same pass. Verify every
suggestion in the current app. The shared file stores fixed names and
counters only. To isolate projects use separate `FLUTTERPILOT_HOME`
directories for the session and CLI. To forget shared counts remove
`repair-counts-v1.json` in that directory (default `~/.flutterpilot`) between
runs. Normal per-project reports and screenshots have separate retention.

### Learn the starting screen's design

Open a representative screen in a debug build before running the feature.
For example, to keep the spacing and type styles of an existing conversion
grid, use the [length plan](fixtures/length-learn.json) or add this object
to your plan.

```json
{
  "visual": {
    "learn": "enforce",
    "viewports": ["390x810", "1180x800"],
    "preview": true
  }
}
```

| `visual.learn` | Behavior |
| --- | --- |
| `suggest` | Default with `--implement`. Share patterns with the builder and report differences for review. |
| `enforce` | Require matching measured layout and type for the learned roles. Use when those components should remain on screen. |
| `off` | Default without `--implement`. Skip the extra reference audit. |

The run takes one extra audit before the first edit or case. With
`viewports` it resizes the window and checks restoration. Preflight
doesn't resize. Repairs and restart checks use the same original reference.
Use `audit_screen_health(conventions: true)` to inspect the available
patterns independently. A normal `designQuality` review can also flag
one spacing, radius or type outlier among at least three matching peers.

The runner groups visible app widgets by nearby widget types, control
state when available, local Flutter theme brightness, direction, text
scale and viewport. It learns a property when at least three instances
agree and none in that group disagree. Explicit `designSpec` scales take
precedence for their categories. Padding and margins use left, top, right,
bottom order. Type uses font size in sp and weight. Measured colors are
always advisory because focus, selection and validation can change them.

The audit keeps at most 48 values per viewport, prioritizing frequent groups
and counting omitted groups. It never uses part of a mixed group as proof.
The builder receives up to eight examples in `designBaseline.patterns`.
The runner checks all learned patterns from that sample. Compare `learned`,
`compared` and `differences` under `learning` in the result. A `styleDrift`
finding includes the viewport, actual and reference values, affected count
and available sources. This starting-screen reference lasts for one
run. Save a named example to share measurements with later sessions.

In enforcement mode the run needs a non-color convention at each requested
size. An unavailable or truncated sample, or the disappearance of a learned
non-color role, makes verification incomplete. For a new screen with
different components, start with suggestions and use explicit relationships
for the design requirements you know. An internally consistent screen can
still be visually weak.

### Restore a measured style regression

Use `--fix-style` when an agent should preserve the existing screen's
repeated styles while implementing a change. Start on that screen in a
debug build. Set `"visual":{"learn":"enforce"}` in the feature plan and
use only `assert_widget` steps. For example, ask for a new title and
assert the exact new text while keeping the form below it unchanged.

```sh
fp feature run plan.json --team team.json --apply --implement --fix-style --repairs 1 --agent-stats --json
```

The flag is optional. It uses one session, one viewport and at least one
repair slot. Actions, setup, restart, reopen, fleet and candidate comparison
are excluded. An invalid combination stops before asking the builder.

Only **visible** groups contribute to the starting reference. When
preserving a particular property matters, add `--require-style padding`.
Repeat the option for other properties such as `type` or `radius`.
The CLI stops before the builder runs if a requested property has no
enforceable group. This checks the property anywhere on the screen.
Use explicit assertions and inspect the relevant controls to verify
a specific instance. An open keyboard may hide the group you care about.

`styleCoverage.properties` lists the enforceable properties on the
starting screen. `styleCoverage.missing` lists unmet requirements.
`keyboardHeight` appears if the starting summary reports an open keyboard.

The CLI can use the **first repair slot** for a local edit when all of the
following hold.

* The implementation passes its assertions, other visual gates, error
  checks, configured quality checks and reviewers. The only learned
  difference is one enforced `styleDrift`.
* The measurements cover the same complete group of at least three
  agreeing controls. They report the same source location and count, with
  no missing or omitted groups.
* The source is an existing file changed by this run. At that exact line
  and column, reverting one literal must reconstruct the original widget
  call exactly. The original source supplies the replacement. Neither the
  runtime nor the agent supplies a new Dart expression for this edit.

Supported cases include direct font sizes and `FontWeight.w…` values,
simple gaps and flex spacing, fixed padding and margins, and circular
corner radii. Expressions, shared theme references, new widgets, colors
and other changes inside the same widget fall back to the normal builder
when repair is allowed. An incomplete observation still stops the run.

The local edit goes through normal revision checks, staging, reload and
fresh verification. The same group must render its original value at
the same location with its full peer count. Configured checks and reviewers
still have to pass. On failure, normal repair limits and rollback apply.
The local correction never adds a retry to the budget.

Read `styleCorrection` in the result for the location, property, actual
and expected values, affected count, attempt number and `remeasured`.
Remeasurement alone does not imply the whole feature passed. Check
`status` and `rollback`. A local correction counts as a second attempt.
`agentStats.repairCalls` counts builder calls and `firstPass` remains false.
See [the Notive trial](feature-pilot-results.md#correcting-a-measured-style-regression).

### Reuse design references across sessions

Open a screen whose design you want to reuse. In the app directory, save it
from a connected debug writer. Here `phone` is the session name. After
updating the CLI, stop and restart any existing session worker first.

```sh
fp feature design save categories --name phone --json
fp feature design list --json
fp feature design show categories --json
```

This reads the current viewport without navigating. It requires a settled
screen with current code and at least three visible peers that agree on a
property and have an app source location. Saving an example makes no claim
about the screen's overall quality. Check its layout warnings separately.

To keep the final screen of a passing feature run, add `--save-design`.
For a shared theme or tokens file outside the measured widgets, add
`--scope` with its existing path. Substitute your own plan and file.

```sh
fp feature run length.json --name phone --save-design length --scope lib/theme.dart --json
fp feature context --focus UnitWidget --json
fp feature design list --focus UnitWidget --json
fp feature design forget categories --json
```

Check `savedDesign.saved`. A failed run preserves the previous example. If
verification passed but no complete sample could be saved, read
`savedDesign.reason`. You can save directly once the screen is ready
without replaying the flow. The run reuses the primary writer's final debug
audit at each requested viewport, after any repair confirmation or restart.
Intermediate checkpoints, simulated conditions and secondary writers are
excluded from the saved example.

**What the next agent gets.** Context and team roles get up to six examples
in `designMemory.patterns`. Focus by widget type or app-relative source path
to prefer screens containing that component. With no matching screen, the
general examples remain available. Repeated observations on one named
screen count once. When fresh references disagree on the same property
and role at a given viewport, FlutterPilot withholds that recommendation.
The role includes nearby widget types, brightness, direction and text scale.
Check the cited component before copying a style. Similar widget trees
can serve different purposes.

**How to read a run.** Explicit `designSpec` categories and live starting
screen measurements take priority. The final audit checks matching roles
and reports `designMemory.compared` and `designMemory.differences` when
there are matches. Up to three `projectStyleDrift` findings show both
values and the source locations. They are advisory and carry no issue
score penalty. [Equally clean repairs](#break-repair-ties-with-saved-styles)
can be compared against these examples. A reviewer can still reject an unintended change.
Use `--no-design-memory` on `context`, `plan` or `run` to skip saved
examples. This is independent of `visual.learn` and explicit saves.

**Where examples live.** The local file
`.dart_tool/flutterpilot/features/designs.json` holds up to 12 names per
project. Reuse a name to replace it. The file contains measurements,
component roles, source locations, file hashes and reference metadata.
It excludes screenshots, field contents, labels, routes and source code.
Selected examples can appear in run reports and team requests. Clearing
`.dart_tool` removes the library.

Each new lookup checks cited source files, the optional scope,
`pubspec.yaml` and `pubspec.lock`. A changed or missing input marks the
whole example stale. `design list` still lists it, and `design show`
withholds the outdated values. Reload or rebuild and save again. Changes
to other files, inherited themes and runtime data may go undetected.
See the [ConverterNOW Android trial](android-field-trials.md#reusing-styles-across-sessions)
for the measured context cost and a one-dp drift check.

### Review a screen without widget keys

On a running debug build, compare `audit_screen_health` at the original
text scale and again with `"condition": "largeText"`. On a resizable
desktop app, try this request at both widths.

```json
{
  "designQuality": true,
  "viewports": ["390x810", "1180x800"],
  "condition": "largeText",
  "preview": true
}
```

Start with `result.layoutHints` in a compact session reply. In MCP the same
field lives under `structuredContent`. It samples the first observed example
per kind, up to eight, with viewport, source and measured details. A sample
can include the number of identical occurrences. The findings count groups
of matching issues across the audit. Read the full artifact for other
locations and compare both previews before changing shared widgets.

| Hint | What to check |
| --- | --- |
| `textHeight` | A line box extends over 2 dp below a height-constrained paragraph. Check the tile height or flex split. A two-line limit alone does not guarantee room for two lines. |
| `narrowText` | Check a column narrower than six scaled font sizes that wraps onto at least four lines. A short word can also leave its last letter alone on a second line. Check available width before shrinking type. |
| `smallNavigation` | A selectable label paints at most 80% of the size requested by the local text scaler, with at least 2 dp lost. Check fixed text scalers and scale-down transforms. |
| `fieldAlignment` | One visible input in a vertical group has different directional insets. Check for a deliberate short field before matching its peers. |

These observations are advisory. They inspect app-created widgets, use
bounded samples and skip rich text for these paragraph checks. The
single-letter check covers unbroken 5–40 letter ASCII words. Text boxes
include font metrics, so a box crossing a boundary need not mean a glyph
was cut. Use the screenshot to decide. The checks cannot certify a whole
screen, offscreen content or a design preference. Open the next state
and recheck it, especially a detail editor or a keyboard-open form.

### Check repeated labels and values

Run `audit_screen_health(designQuality: true)`. The audit can recognize
a short column of repeated text labels and numeric values, even without
widget keys. A `summaryDrift` hint shows the first inconsistency in a
group and its source. Review deliberate emphasis, totals and status
colors before changing shared styles. Only the explicit rule blocks a
feature on these differences.

For a uniform table, place keys directly on the Text widgets. List the
pairs in reading order. This example checks total, open and completed
task counts, each rendered with equal emphasis.

```json
{
  "check": "summaryRows",
  "keys": ["totalLabel", "totalValue", "openLabel", "openValue",
           "doneLabel", "doneValue"]
}
```

Put this object in `visual.designSpec.composition`. See the
[complete test plan](fixtures/summary-rows.json) for the separate numeric
assertions. The rule checks the actual text positions, including RTL.
Equally sized wrappers can still contain misaligned text.

* Align label starts and value ends within 2 dp. Allow at least 8 dp
  between columns. Wrapped labels may share a row with a single-line value.
* Leave at least 4 dp between row boxes and keep the range of these gaps
  within 2 dp. A taller label can use more vertical space.
* Match scaled size, weight and solid text color including ancestor opacity
  within each column. This compares resolved text styles. Background
  blending, font family and custom painting need separate inspection.

The first failure identifies a target and a peer. The structured indices
are zero-based positions in the supplied keys. The feature runner maps them
back to keys. A majority style, when present, provides a reference even if
the first row is the outlier. A tie needs human judgment. The rule returns
measurements without label or value text.

Automatic discovery checks up to eight groups of 3–6 adjacent numeric rows
in small Columns. It supports common layout wrappers, plain numbers and
percentages. It skips complex controls and groups covered by a declared
rule. Absence of a hint cannot prove that a group was measured.
See the [two-app trials](feature-pilot-results.md#two-independent-summary-features).

### Check heading and paragraph groups

On a new screen, check that a heading is closer to its own text than to
the preceding paragraph. Even a layout that uses only 8 dp gaps can
make section boundaries hard to follow.

Run `audit_screen_health(designQuality: true, preview: true)` in a debug
build. A `sectionSpacing` hint shows the first ambiguous boundary in a
group, with the measured space above the heading and the two nearby
heading-to-body gaps. Check the screenshot for intentional grouping.
The hint is advisory unless you add `"failOn":["sectionSpacing"]` to
`visual`. For guaranteed coverage of a given group, declare it explicitly.

```json
{
  "visual": {
    "learn": "off",
    "states": ["largeText"],
    "designSpec": {
      "composition": [
        {
          "check": "sectionStack",
          "keys": ["title1", "body1", "title2", "body2", "title3", "body3"]
        }
      ]
    }
  }
}
```

Use 2–6 pairs of visible plain Text widgets in reading order. Place the
keys directly on the Text widgets. This preset suits a guide or a help
page with uniform sections. For intentionally distinct sections, choose
individual checks. See the [sample feature plan](fixtures/section-stack.json).

* Leave 4–16 dp from each heading box to its paragraph. Put at least
  8 dp more between sections than inside **either** adjacent pair.
  For example, try 8 dp inside and 24 dp between. Keep each set of gaps
  consistent within 2 dp. Wrapped lines can increase the paragraph height.
* Align leading text edges within 2 dp, using the right edge in RTL.
  Use a larger scaled heading or a heavier weight at the same size.
  Match scaled size, weight and solid text color including ancestor
  opacity across headings, and separately across bodies.
* Keep every block visible. Missing or unsupported keys leave the check
  incomplete. Measured clipping, including ellipsized lines, fails it.
  Split a long scrollable page into visible groups at separate checkpoints.

The first failure identifies a target and a peer. The result also lists
other issues by role and section number when they fit. With only two
different examples, compare both before choosing which to change.
The check returns positions and measurements without copying the text.

Automatic discovery considers up to 48 app-created Columns with 3–24
children. It looks for 3–6 complete pairs in a flat Column or adjacent
two-text Columns with a repeating, stronger heading style. It skips
mixed content, dividers, partial groups and declared pairs. The hint
compares gaps only and is more conservative than the preset. It looks for
a section break no larger than the bigger adjacent internal gap (4–32 dp),
allowing for rounding. No hint by itself proves coverage. These thresholds
are FlutterPilot design choices. See the [Android trials](feature-pilot-results.md#grouping-on-new-guide-screens).

### Start with a pattern when there are no peers

Run `fp feature patterns` anywhere for the offline catalog and example.
Pick the checks that describe the intended design. Pass them in
`visual.designSpec.composition` on a feature plan, or in
`designSpec.composition` on `audit_screen_health`. The builder and reviewers
receive the selected `designPatterns` once per kind. No reference screen or
extra audit is needed for these rules. Set `visual.learn` to `off` to skip
learning when implementing a new screen.

```json
{
  "visual": {
    "learn": "off",
    "preview": true,
    "designSpec": {
      "composition": [
        {"check":"fieldPair","keys":["filter.from","filter.to"]},
        {"check":"emptyState","keys":["filter.title","filter.body"]},
        {"check":"primaryAction","keys":["filter.clear"]}
      ]
    }
  }
}
```

| Check | Put unique string keys directly on | What the opt-in pattern requires |
| --- | --- | --- |
| `fieldPair` | Two equally important TextField or TextFormField controls in reading order | Visible widths of 144–560 dp, 8–32 dp apart. Match widths and align the start edges in a column or top edges in a row within 2 dp. |
| `emptyState` | Two plain Text widgets, heading then explanation | A larger heading or a heavier one at equal scaled size. Leave 4–24 dp between boxes. All lines must be visible, up to 560 dp wide, with starts or centers aligned within 2 dp. |
| `sectionStack` | 2–6 plain Text heading and body pairs | Keep each heading with its paragraph, with aligned starts, consistent styles per role and larger gaps between sections. |
| `summaryRows` | 3–6 pairs of plain Text widgets, label then value in each row | Aligned columns, consistent text styles per column, even spacing with no clipped lines. |
| `primaryAction` | One enabled Material touch button | At least 48×48 dp visible with a hittable center. No tap is sent. Check the actual outcome separately. |

These are FlutterPilot presets for specific layouts. The ranges are design
choices and allow half a logical pixel for rounding. For a dense desktop
toolbar, unequal inputs or a deliberately different layout, choose individual
relationships below. A tight form preset can flag a legitimate 36 dp gap
in a conversion grid. Explanations over 2,048 characters or 192 non-space
runs per block, missing or ambiguous keys and unsupported widget roles leave
the check incomplete. Paint clips are approximate. A reachable center cannot
prove that every corner is usable or that the handler works.

The [history filter example](fixtures/history-filters.json) targets a
[diagnostic dialog](feature-pilot-results.md#three-first-drafts-of-a-filter-dialog)
in a lab copy. Adapt its keys to your own app. On Android, omit `viewports`,
focus and type in the bottom field, and confirm the keyboard inset in
`get_app_summary`. Audit the open dialog before tapping. A gesture can hide
the keyboard and conceal the obstruction. Check `assert_widget` with
`visibility: "actionable"`, then exercise the button and verify the result.
Use `native_screenshot` for the system keyboard itself.

### Check relationships across layouts

When two fields stack on a phone and sit side by side on a desktop, test
their leading edges on the phone and their top edges on the desktop. Add
the following `visual` object to a feature plan, or send its contents to
`audit_screen_health`. Each rule runs inside the existing layout audit, before
the original window is restored.

```json
{
  "visual": {
    "viewports": ["phone", "desktop"],
    "designSpec": {
      "composition": [
        {"check":"start", "keys":["city","country"], "at":"phone"},
        {"check":"gapY", "keys":["city","country"], "dp":12, "at":"phone"},
        {"check":"top", "keys":["city","country"], "at":"desktop"},
        {"check":"gapX", "keys":["city","country"], "dp":16, "at":"desktop"},
        {"check":"maxWidth", "keys":["addressForm"], "dp":720},
        {"check":"hierarchy", "keys":["formTitle","instructions"]}
      ]
    }
  }
}
```

Supply 1–8 rules. Use visible, unique `ValueKey<String>` values on widgets
created in the app. `at` must match an entry in `viewports` exactly. Omit
it to check every audited size, including the current size on a phone.
Choose keys available at the end of the cases and again after any requested
restart. See the [ConverterNOW example](fixtures/length-composition.json).

| Check | Measurement |
| --- | --- |
| `start`, `top` | Signed difference between box edges. Start uses the right edge in RTL. |
| `gapX`, `gapY` | Space between the boxes in reading order or from top to bottom. A negative gap indicates overlap along that axis. |
| `maxWidth` | Upper bound for one rendered box. |
| `hierarchy` | Two plain Text widgets, heading first. Require a larger scaled font or equal scaled size with heavier weight. |

Geometry uses global logical coordinates and allows half a dp of rounding.
Measure the widget whose **box** matters. A full-width Text box can contain
centered glyphs. Text emphasis uses Flutter text scaling and the resolved
weight. Custom painting and visual effects can change perceived emphasis.

The structured report supplies `compositionErrors` in `findings` and up to
32 measurements in `composition`. A missing, duplicate or hidden target, an
unmeasurable style or an SDK without rule support makes the review incomplete.
A measured violation blocks the feature and gives the builder its rule,
keys, viewport, source when available, actual value and expectation.

Without explicit rules, design review still flags a semantic header that
has no more type emphasis than the next aligned paragraph. It also looks for
one small gap outlier among at least five repeated siblings. Both suggestions
are advisory. Check grouping, color and the local theme before applying them.

### Check grid spacing and alignment

Call `audit_screen_health(designQuality: true, condition: "current", preview: true)`.
Repeat with `condition: "largeText"`. Read the source and measurements in
`layoutHints`. The same checks run during feature verification.

* `gridSpace` estimates the whole-dp row height that would fit one
  additional complete row. It measures the vertical span from the icon to
  the last caption line, including the gap. It only suggests a trial when
  the tallest group uses at most 60% of its slot, another full row of
  items exists and the trial leaves at least 24 dp of total spare height
  in a slot of at least 48 dp. Keep the icon and text sizes. Check the flex
  split, the longest label, other locales, and the preview at 2× before
  adopting a new `mainAxisExtent`. A sparse grid can be intentional.
* `gridAlignment` locates a single icon 4–16 dp off center among equally
  wide peers whose centers are within 1 dp. The column is counted from
  the left even in RTL. Check for deliberate optical adjustments.

These heuristics look for at least two full rows and two columns at the
start of a regular vertical grid. They sample up to 48 app-created
two-child Columns with an icon or image above plain text. They skip
unrecognized slots, mixed icon heights and clipped captions. The
estimate uses current layout boxes. Offscreen labels, overlays and
custom drawing can change the result. Neither finding fails a check
unless included in `visual.failOn`.

### Compare rows across a screen

On a phone, open the screen and run
`audit_screen_health(designQuality: true, preview: true)`. Repeat with
`condition: "largeText"`. The same checks run on feature checkpoints.
They measure repeated layout boxes, including margins. A painted edge
can differ from its layout box.

| Advisory | What to inspect |
| --- | --- |
| `panelAlignment` | One row starts or ends 6–64 dp away from the shared edge of its peers. Compare the reported width and directional insets. Preserve deliberate indentation. |
| `panelGutters` | On a phone-width view, rows occupy 45–72% of the available width, or one margin is at least 40 dp with at least 32 dp of imbalance. Check for cumulative padding. |
| `nestedPanels` | Each decorated row contains another large decorated surface. The hint totals their height differences. Compare one layer while preserving touch feedback and intentional grouping. |

The scan considers up to 64 app-created Material tiles, Cards and
rectangular decorated Containers or DecoratedBoxes. It looks for at least
three fully visible rows of the same broad kind in a vertical Column or
list. Each needs at least 144 dp of width, 40–280 dp of height and at
most 24 dp between neighbors. The margin check uses a full-width scroll
area or Scaffold on a 300–600 dp view after horizontal safe insets.
Nested surfaces must occupy at least 70% of the row width and 55% of its
height, with at least 16 dp of width and 8 dp of height outside them.
When available, inset hints point to the local Padding with the largest
horizontal contribution between the row and its list. Inspect the
surrounding constraints before editing it.

These are review suggestions. For example, promote only `panelAlignment`
with `visual.failOn` to require aligned controls while letting the other
hints inform [repair comparison](#compare-independent-repairs).
Assert the items that must remain on screen. A shorter list or a custom
painter can produce fewer hints without a better layout. See the
[Settings example](fixtures/settings-panels.json) and
[Android comparison](feature-pilot-results.md#comparing-appearance-settings-in-converternow).

### Review repeated list rows

Use `audit_screen_health(designQuality: true, preview: true)` in a debug
build. The same checks run on feature checkpoints. Read `layoutHints`
for the first location and measurements of each kind. The checks use
the existing frame and never send the labels in these hints.

| Advisory | What triggered it | What to try |
| --- | --- | --- |
| `cardStack` | At least four similar single-action ListTiles, each in its own Card, with at least 24 dp of combined vertical overhead | Preview a shared surface with dividers. Keep cards that convey grouping or independent actions. |
| `rowAlignment` | One title box starts 3–16 dp away from at least three matching peers with no leading widgets or equally wide leading icons | Compare directional `contentPadding` and check for intentional nesting. |
| `weakHierarchy` | At least three matching pairs use the same type and color, or the subtitle is substantially larger or heavier with no color distinction | Decide which line matters most. Check the suggested TextTheme role and preserve intentional emphasis on a value. |

These are review prompts. Include a kind in `visual.failOn` to require a
fix. Independent repair comparison also checks for increases in advisory
counts. The scan considers up to 48 app-created Material ListTiles. It
compares fully visible rows with matching sizes and slots, skipping
selected, disabled and three-line tiles. Custom lists and visual effects
outside the text style may need a separate review.

See the [Notive controls and seeded variants](android-field-trials.md#list-design-checks-in-notive).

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
  An optional [local style correction](#restore-a-measured-style-regression)
  uses the first of those slots when eligible.
  Repeated failures stop the loop. A failed action sequence requires
  `--repeat-cases` for another attempt. Use it only with disposable, repeatable
  data. It cannot undo app changes or external side effects.
* Each adapter reads one UTF-8 JSON object on stdin, including `version` (1),
  `role`, instructions, brief, criteria names, project context and references.
  The `controls` map groups required selector keys by action, including
  readback controls. It omits input text, expected values and mock bodies.
  Builders get `fieldGuidance` when a plan uses `enter_text` or supplies
  a string in `fill_form`, including in a retry. This asks for an accessible
  name that survives typing, whitespace and clearing. It includes no form
  values. A toggle-only batch does not add this guidance.
  Labels, notes, evidence and screenshots may still contain private data.
  A repair sees the previous attempt. The optional `design`, `testing` and
  `performance` reviewers run independently on the same observations and
  quality results. All must approve. Return one JSON object on stdout within
  `--timeout` seconds per command (180 by default). The limits are 1 MiB
  input and 512 KiB output.
* Reviewers return `{"passed":false,"findings":["Name field clips at 390 dp"]}`.
  A builder returns `{"edits":[{"path":"lib/profile.dart","before":"...","after":"..."}]}`.
  Each of 1–24 literal replacements must match exactly once, including
  indentation. For a file with consistent LF or CRLF endings, the workflow
  adapts line breaks in both strings to match the file. Mixed endings require
  literal matches. A mismatch identifies the edit number without quoting
  source. Staging checks every edit before the first write. Use `null` for the
  previous content of a new file in an existing lib directory. Link traversal,
  paths outside lib, .g.dart and .freezed.dart files are rejected. Hot reload
  cannot apply native, asset or startup changes. Rebuild those separately.

## Check a proposal before writing

Run `fp feature check edits.json --json` from the app root, or pass `-`
to read a builder response from stdin. Supply the exact `edits` object,
without agent usage metadata. This example requires the matching line in
`lib/settings.dart`.

```json
{"edits":[{"path":"lib/settings.dart","before":"content: picker,","after":"content: LayoutBuilder(builder: buildPicker),"}]}
```

If the content sits directly in a Material `AlertDialog`, expect
`intrinsicSize` with a location in the **proposed** file. Move the builder
outside the dialog or bound the content. The command opens only the
selected files and the project manifest. It needs no model, running app
or session, writes no files and returns exit code 1 on rejection.

The same checks run automatically before a workflow writes any proposal.
All hunks are composed before parsing. FlutterPilot compares occurrences
by diagnostic code per file, so a line shift alone cannot turn an existing
issue into a new one. Up to five issues include a code, location and fix.

* `syntax` flags new parser errors. The parser uses the SDK lower bound
  in `pubspec.yaml` when available and its own default otherwise.
* `intrinsicSize` checks for `LayoutBuilder` and scrolling viewports under
  intrinsic sizing, including dialog content. An intervening explicit
  dimension can stop the check for that axis.
* `unboundedFlex` checks `Expanded` and `Spacer` directly inside a
  `Column` or `Row` in a scroll view along the same axis.
* `unboundedViewport` checks for a `ListView`, `GridView`,
  `CustomScrollView` or `PageView` directly in a `Column` or `Row`.
  Give the viewport a finite extent or use `Expanded` when the parent
  has a bounded main axis. [Shrink wrapping](https://api.flutter.dev/flutter/widgets/ScrollView/shrinkWrap.html)
  can help along the scroll direction. The cross axis still needs a limit.

The layout checks recognize direct Flutter material, widgets and cupertino
imports. They use syntax without resolving types. Helpers, custom wrappers,
re-exports, dynamic constraints and changes that replace one existing issue
with another of the same code may escape detection. A pass still needs
runtime checks. Use `--analyze` on the feature run for type errors.

`reloadHints` are advisory. Editing an existing `main` or changing
`initState` on a class that directly extends `State` can leave the open
screen using old initialization. Reopen it when safe, or restart and
restore the starting state before making another judgment. FlutterPilot
does not restart the app automatically for these hints.

A rejected proposal uses one builder slot. With remaining repair budget,
the next request includes `rejectedProposal.issues` and the last measured
attempt, if any. Return a complete replacement against the files on disk.
The rejected draft triggers no reload or UI actions. Repeated identical
rejections stop sequential repairs. In comparison mode the rejected
candidate is ineligible and any earlier winner still needs confirmation.
The compact result counts `rejectedProposals` and reports `rejected` on a
final rejection. The saved report retains each attempt's diagnostics.

## Predict layout before writing

From the app root, check a builder draft against the same plan you use
for verification.

```sh
fp feature check edits.json --plan plan.json --json
```

`--plan` reads a full, validated feature plan. Omit it for checks that
only need the proposed source. The CLI returns up to five new
`layoutHints` with locations in the composed draft. They are advisory.
A draft with hints can still pass, and an empty list says nothing about
the quality of the rendered screen. Clean replies omit the field.

* `fixedOverflow` adds the known widths or heights of fixed children and
  the gaps between them. It compares that total with a literal parent
  size after padding. A 248 dp box with 8 dp on each side leaves 232 dp.
  Two children of 132 and 116 dp plus a 12 dp gap need 260 dp. That gives
  the agent a specific 28 dp shortfall to address before reloading.
* `narrowViewport` compares fixed row content against the smallest
  requested `visual.viewports` width for simple screen layouts. Check
  whether that branch is actually used on the narrow screen.
* `rowText` and `unboundedInput` flag direct text and decorated fields in
  a [Row](https://api.flutter.dev/flutter/widgets/Row-class.html).
  Check the longest translation and the input theme's constraints.
  `tightText` estimates a single line at 1× or 2× when both font size and
  [line height](https://api.flutter.dev/flutter/painting/TextStyle/height.html)
  are explicit. Actual fonts and scaling can change the result.
* `designSpec` compares literal padding, margins, gaps, font sizes, radii
  and colors with the supplied `visual.designSpec` lists. For numeric
  values it suggests a nearby approved value. Choose the right design
  role before changing the code. Theme expressions are left alone.

The comparison suppresses existing hints by kind, code and advice within
each file. A changed size can bring a warning back. Checks stop short of
resolving dynamic expressions and custom layout behavior. Recheck the
rendered layout, especially with large text and the keyboard visible.

`feature run` performs the same checks with the current plan automatically.
Reviewers receive `layoutHints` alongside live evidence. A repair builder
can read them on the preceding measured attempt. The compact reply shows
the last attempt's hints. See the [Android measurements](feature-pilot-results.md#predicting-overflow-in-notive).

## Diagnose a failed assertion

Check `diagnosis` in the compact `fp feature run` reply before asking a
builder to fix a failed case. It gives the case, the 1-based `failedStep`,
a `kind` and advice. For example, the following observation means Create
was on screen but the system keyboard covered it.

```json
{"kind":"keyboardCovered","case":"Enable valid name","failedStep":3}
```

| Observation | What to do |
| --- | --- |
| `loading` | A progress indicator was present when the check failed. The run stops as incomplete before a repair or reopen. Check the current state, then wait for the intended result. Never repeat a submission based on this signal alone. |
| `keyboardCovered` | Inspect the layout with the keyboard open. Check the bottom inset or scroll the action into view. |
| `notVisible` or `notActionable` | Check clipping, scroll position, enabled state and tap handling. |
| `ambiguous` or `notFound` | Check the current route and exact key before changing the app. |
| `valueMismatch`, `enabledMismatch`, `textNotVisible` or `countMismatch` | Inspect the binding, validation rules, expected values or filters. A mismatch is evidence to investigate. |
| `passedAfterReopen` | The same code passed after a supervised reopen. Check whether initialization was stale. The full original observation is in `beforeReopen`. |

With the updated SDK and server, `assert_widget` and `execute_action_chain`
carry the optional `failureKind` in structured results. A batch of assertions
reports it per failed item. Feature plans accept a diagnosis only when the
failure and step counts agree. Older SDKs can omit the field. After updating
the SDK, restart the app to register the new extension handlers and use an
updated writer session.

The keyboard check uses target geometry, viewport and paint clips. An open
keyboard by itself proves nothing. Loading takes precedence when FlutterPilot
detects an indeterminate progress indicator. An unrelated spinner can cause a
conservative stop. An ordinary fixed-value progress bar does not. Apps with
custom loading animations may need an explicit `wait_for` step. These signals
never turn a failed assertion into a pass. A hidden, ambiguous, covered or
non-actionable target rules out an automatic reopen.

## Recheck an open screen

Hot reload preserves the state of an open dialog. A new listener registered
in `initState` can be missing until you reopen it. By default FlutterPilot
can return `recheckAdvice` after a failed assertion. It leaves the screen
alone. For a disposable test where closing discards only test data, you can
authorize one close and reopen before another builder call.

Pick both controls yourself. Keep them in a separate, trusted JSON file,
such as [this Notive example](fixtures/notive-reopen.json).

```json
{"type":"CreateFolderDialog","close":"Cancel","open":"New Folder"}
```

Open the dialog in a debug writer session. Review the entire plan, including
any side effects of typing values again. For a single builder proposal run

```sh
fp feature run plan.json --team /trusted/team.json --implement --apply --repeat-cases --reopen /trusted/reopen.json --repairs 0 --agent-stats --json
```

* `--reopen` requires `--apply --repeat-cases` and one writer session.
  Each case must contain only `name` and `steps`. Visual checkpoints work.
  Run setup, retries, per-case reviews, repair comparisons, profiling and
  process restarts separately. The `reopen` actions in persistence criteria
  serve a different purpose and cannot authorize these taps.
* A change to `initState` in a class extending `State<T>` must match the
  selected widget type `T`. The first failure must be a confirmed
  `assert_widget` after only assertions, waits or text entry. Any earlier
  tap, current app error, incomplete evidence or blocking visual finding
  rules out a recheck.
* In one action chain the worker checks for one matching widget, waits for
  the close control, taps it, waits for the open control, checks the widget
  is gone, taps open and verifies the control and widget returned. This
  checks visibility. Flutter can still reuse state. Choose a screen whose
  close action actually disposes it.
* The same worker reruns the original cases and visual checks on the same
  app and device, without a second reload or builder call. The regular
  quality checks and reviewers still decide the outcome. A persistent
  failure follows the usual repair budget. A broken transition stops the
  run. If `needsInspection` is set, inspect the app and files before
  `fp feature acknowledge RUN_ID`.

The summary's `recheck` identifies the attempt, original case and step,
widget type, outcome and duration. `transitionFailedStep` identifies a
failed step in the eight-step transition when available. The local report
keeps the original observation in `attempts[].beforeReopen` and the new
one in `attempts[].evidence`. The next agent gets the new evidence and
compact recheck result. A first attempt that needed reopening always has
`firstPass: false` with `--implement --agent-stats`. See the
[Android results](feature-pilot-results.md#rechecking-a-mounted-notive-dialog).

## Measure agent usage

Add `--agent-stats` with `--team`. For a single attempt on a disposable
checkout, start a writer session, open the starting screen and run

```sh
fp feature run plan.json --team /trusted/team.json --implement --apply --repairs 0 --agent-stats --json
```

The compact `agentStats` object counts adapter `calls`, sequential builder
`repairCalls` and `reportedCalls` with usable token data. Independent
alternatives have their own `candidateCalls` count. With `--implement`,
`firstPass` records the first verdict across proposal checks, selected
runtime checks, local commands and reviewers. A rejected initial draft
counts as false. A later repair cannot change it.
A first attempt interrupted before a verdict omits this field. Track those
runs separately when comparing workflows.

The run report adds `byCall` with each role, elapsed milliseconds, whether
it returned a valid reply and, when available, attempt and usage. Reviewers
can overlap. Use the run's `elapsedMs` for overall time. `inputTokens` and
`outputTokens` cover reporting calls only. `cachedInputTokens` is included
in input and shown when each reporting call supplied it. `totalTokens`
appears only with at least one call and complete coverage. Counts come
from the adapters. They do not include a parent agent's conversation.

For planning, use `fp feature plan brief.json --team /trusted/team.json
--out plan.json --agent-stats --json`. The CLI reports usage separately
from the plan. Prewritten criteria run locally and use zero adapter calls.
See the [adapter protocol](../tool/feature_team/README.md#report-token-usage)
and [measured Android examples](feature-pilot-results.md#live-agent-trials-on-android).

## Compare independent repairs

When the behavior already works but a layout check fails, let a trusted
builder propose alternatives for the **same original source**. Open the
screen in a debug app with an active writer session. Use a plan that
only asserts the existing UI and checkpoints every case. See the
[ConverterNOW grid example](fixtures/category-repairs.json).

```sh
fp feature run category-repairs.json --team /trusted/team.json --apply --compare-repairs --repairs 2 --json
```

* A passing baseline finishes immediately. A comparison needs passing
  behavioral assertions and a measured visual failure. Choose two or
  three proposals. Navigation, taps, text entry, setup, implementation
  and restarts are excluded. `--repeat-cases` cannot authorize them here.
* Each builder request adds `candidate` (starting at 1), `candidateCount`
  and `priorCandidates` to the baseline evidence. The adapter still returns
  one ordinary `edits` array. FlutterPilot restores the original files and
  hot reloads the same app between proposals. Use edits that can take
  effect through hot reload. This does not restore app data or reset
  in-memory state.
* The same assertions, reviews, analysis and tests requested for the
  run apply to each candidate. The measured phase, state, viewport,
  text scale and keyboard insets must match. An increased issue count
  in a scored category for a phase and state rules out a candidate,
  with the [repeated style exception](#when-more-content-fits-at-large-text)
  below. `gridSpace` is a trial suggestion and
  excluded from scoring. An explicit `failOn` still applies. Counts
  combine all viewports in that state.
  A changed location or severity within one count can escape detection.
  Review the previews, especially when a fix changes information density.
* Among eligible patches the smallest total number of scored issues
  wins. For a tie, check [grid capacity](#keep-grid-items-in-view).
  FlutterPilot reapplies the exact
  winner and checks it again, including the selected reviews and tests.
  If confirmation fails or no patch qualifies, it attempts rollback.
  Incomplete observations stop the run. Inspect `comparison.candidates`,
  `comparison.confirmation`, `comparison.selected` and any rollback result.
* Two proposals can cost four verifications including baseline and
  confirmation. Compare one screen first, then verify the selected edit
  with a separate full flow on each target. See the
  [two-emulator trial](android-field-trials.md#feature-checkpoints-and-repair-selection).

### When more content fits at large text

A shorter layout can reveal a swatch or spacer already visible on the
same page at ordinary scale. The comparison keeps its advisory in the
total. Increasing `outsideScheme`, `offGridSpacing` or `offGridRadii`
at 2× does not disqualify a repair when all of these checks pass for
that category and session.

* The checkpoint covers one viewport at the current scale below 2× and
  at 2×, with no keyboard inset.
* Both attempts have the same complete set of current-scale observations,
  including repetitions. A site includes the source path, line, column,
  widget type and measured value. Each attempt's 2× observations are
  fully contained in its own current-scale set.
* The requested checks still pass. Explicit `failOn` rules, accessibility
  findings and layout problems retain their usual behavior. Confirmation
  rechecks the evidence against the baseline and cannot increase any
  scored count over the chosen proposal.

`comparison.candidates[].alreadyVisibleAtCurrentScale` records the extra
counts. Anchored audits can return compact site identifiers under
`conditions[].styleSites`. The worker compares those locally. The CLI
omits comparison fingerprints from builder and reviewer requests.
Missing evidence, shifted source locations, incomplete samples, more
than 15 sites in a category or older workers retain the strict count
check. A matching site describes a style in code. It cannot establish
the identity or intent of a data item rendered there.

### Keep grid items in view

Place the checkpoint marker on an item in the first row of a vertical
grid, as in the [category plan](fixtures/category-repairs.json).
With a current SDK and server, the measurements include
`"grid":{"visible":6,"total":20}` when the grid starts at scroll offset
zero and has a known item count. The direct tool equivalent is
`audit_screen_health(designQuality: true, condition: "largeText", anchor: "gridtile-0")`.
Check `conditions[].grid` for an audit or the checkpoint's
`states[].measurements[].grid` in the saved feature report.

Among equally clean repairs, a later proposal wins if it retains more
complete cells on at least one measured layout and loses none on any
other layout or device. Credit stops at the original count for each
sample. If a grid
measurement is missing or the item total changed, skip that tie-break.
A winner with comparable measurements must reproduce its retained
counts during confirmation. Check `comparison.baselineGridCells` and
each candidate's `retainedGridCells` for totals across all samples.
`tieBreak: "retainedGridCells"` records when this rule changed the lead.

The count excludes partially clipped cells and offscreen cache entries.
The audit never builds or scrolls to another row. Horizontal, reversed,
unknown-length and large mounted grids (over 128 children) are omitted.
A slot can still have content obscured by an overlay. The same total
does not prove that item identities or label quality stayed the same.
Check the previews and run your behavior plan after selecting a repair.

### Break repair ties with saved styles

When issue totals and per-layout grid measurements match, the runner
checks [saved project examples](#reuse-design-references-across-sessions).
Only a strict reduction in differences across the same repeated roles can
change the lead. A new mismatch on another device, a lost style measurement
or a color change alone cannot win. Each device must supply comparable
non-color properties with at least three observed instances per role.
Other ties keep the earlier proposal. Use `--no-design-memory` to skip this
comparison.

Read `comparison.candidates[].designFit` for totals across devices.
`tieBreak: "designFit"` means the later candidate took the lead.
`keptPriorFor: "designFit"` identifies a closer earlier match. The chosen
repair has to reproduce the coverage and grid measurements without new
style differences on confirmation. Otherwise the runner attempts rollback.
Outside a comparison, saved examples remain advisory.

See [the Android trials](android-field-trials.md#choosing-between-grid-repairs)
for both tie-breaks and the measured cost.

### Compare repairs across devices

Open the same screen on each device. Use debug builds from the same
checkout and a separate [writer session](session-workflows.md#connect)
for each app. In the app folder, substitute the VM service URIs printed
by each `flutter run`. Keep those URIs private.

```sh
fp session start --server /path/to/fp_server --name small --uri "<small-vm-uri>"
fp session start --server /path/to/fp_server --name pixel --uri "<pixel-vm-uri>"
fp feature preflight category-repairs.json --name small --also pixel --json
fp feature run category-repairs.json --name small --also pixel --json
```

Preflight checks readiness and distinct app identities. The last command
runs the checks in parallel and leaves the source alone. Use it to see
which layouts fail. To compare edits, pass the same session names again.

```sh
fp feature run category-repairs.json --name small --also pixel --team /trusted/team.json --apply --compare-repairs --repairs 2 --json
```

* Repeat `--also NAME` for more writers. Each case must consist of assertions
  and have a visual checkpoint. Keep each session on its original device
  throughout the run. Local device labels such as `default` can repeat.
* The builder proposes one patch for the shared checkout. Each round waits
  for all sessions before changing source again. Project tests, analysis and
  each reviewer run once per round. Reviewers see evidence from every target.
* Compare each session with its own baseline. An increase in any issue count
  on one device disqualifies the proposal even if the combined total falls.
  The lowest total among eligible proposals wins. All sessions must confirm it.
* Read `targets`, `comparison.baselineBySession` and each candidate's `targets`
  by session name. Resolve a preview in the session that produced it with
  `fp session --name pixel --json artifact -- ID`. For detailed evidence,
  inspect `attempts[].evidence.targets` in the report. Oversized reports
  retain the comparison summary.
* If a session disappears during a patch, FlutterPilot attempts to restore the
  original files and reload only confirmed sessions. Inspect `rollback.targets`
  and `needsInspection` before continuing. Follow [recovery](#recover-safely)
  and run the complete behavior plan separately on each device.

See the [joint ConverterNOW trial](android-field-trials.md#joint-repair-comparison)
for a repair that failed only on the wider phone.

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
