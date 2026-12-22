---
name: fp-sdk-feature-review
description: Build or review a Flutter feature against the app's existing design and verify user outcomes in a running app with FlutterPilot.
---

# Review a Flutter feature

Call `get_app_summary()` for the current route, controls and errors. If a
tool is missing, check `get_app_summary(setup: true)` and the tool schema.
Use the connected app's actual keys and labels in place of the examples.

<!-- include: feature-review -->

## Run a feature plan from the shell

With a recent FlutterPilot CLI, use `fp feature context --focus lib/main.dart`
to find likely components, routes and tests. Confirm matches in source.
Generate a plan with `fp feature plan criteria.json --out plan.json` or use an
existing plan. Each criterion has a name, actions and an expected keyed value.
With a writer session, use `fp feature preflight plan.json --json` to check
references before editing, then `fp feature run plan.json --json`.
For persistence, give the criterion a reopen path to the same value. Use
`--restart` only when authorized to stop and rebuild this disposable app.
Check the post-restart result separately. Never save again in the reopen path.
Reserve references for controls already visible. Target new controls in steps.
Use an exact key on a plain Text to check a specific result in a list.
Set review to true on a case to check its screen before fixture cleanup.
Inspect incomplete results with `fp feature show RUN_ID` and check the app
before retrying. Use trusted team programs only with explicit authorization.
Keep edits and replay off unless the user permits them on disposable data.

## Match a neighboring screen

Pick an existing control with the same role and hierarchy. Use
`inspect_widget(key: "Edit profile", reference: true)` to locate its
implementation, surrounding padding, text style and fill. On older servers
use `inspect_widget(key: "Edit profile", style: true)`. Trace those values to
the shared component, theme or spacing tokens before adding a new style.
Include the app's disabled, loading and error behavior where applicable.

## Reuse saved project styles

Before editing, run `fp feature context --focus WidgetName --json` or
`fp feature design list --focus WidgetName --json`. Use `designMemory`
examples for matching components, theme, direction, text scale and viewport.
Inspect the cited source. Follow the brief, explicit design rules and live
references first. A `projectStyleDrift` finding calls for review. It cannot
establish that a deliberate variation is wrong.

To keep a representative debug screen, use `fp feature design save ID`
with an optional `--scope lib/theme.dart`. For a verified feature, add
`--save-design ID` to `fp feature run` and check `savedDesign.saved`.
Refresh stale references from the screen or remove them with
`fp feature design forget ID`. Use `--no-design-memory` for an
independent context, plan or run.

## Learn from the starting screen

Open a representative screen before `fp feature run`. With `--implement`,
the builder sees `designBaseline` by default. The runner compares repeated
styles at each requested width and keeps the original reference for repairs.
Look at `styleDrift` findings for the actual value, peer value and locations.
Prefer the app’s repeated spacing over generic grid hints. Confirm the role
and state match. Color differences alone are advisory.

Use `"visual":{"learn":"suggest"}` for a review without implementation.
Choose `"enforce"` only when the same components must retain their styles
through the final check and any restart. Missing measurements then block a
pass. Choose `"off"` to skip the extra reference audit.

## Design a component without a reference

Run `fp feature patterns` offline. Select only patterns that suit the job
and place them in `visual.designSpec.composition`. Use `fieldPair` for
two equally important fields, `emptyState` for a title and explanation,
and `primaryAction` for an enabled touch button. Put keys on the widgets
themselves. For 2–6 sections, use `sectionStack` with alternating heading
and body Text keys. Leave at least 8dp more between sections than within
them. Review `sectionSpacing` hints for groups inferred without keys.
Use `summaryRows` for 3–6 uniform label/value pairs in row
order. Compare the reported row with its peer before changing a shared
style. Keep intentional status colors and totals separate. Check project
UI imports and localization delegates first.
Review `panelGutters`, `panelAlignment` and `nestedPanels` on repeated
rows. Compare a shared inset or a single surface with the original at
both text scales. Keep deliberate hierarchy and separate actions.
A compact theme can shrink the actual target even with minimumSize set.
Verify the measured bounds, then test the action and its result.

## Keep evidence while moving through a feature

Split opening, editing, saving and returning into named cases with one
asserted outcome each. With `visual.checkpoints: true`, end each case on
a unique visible key or exact label at every requested size. For selected
cases use `"checkpoints":{"Open editor":"titleField"}` inside `visual`.
Keep each attempt within 12 samples including the final screen. Read
findings and previews by phase, state and viewport. An incomplete screen
marker stops later actions. Inspect it before retrying a write.
The final case owns reference pairs and explicit design rules.
Use `visual.failOn` to make selected reported advisories block a run,
for example `["textHeight","narrowText"]` for a caption layout.

For Android text entry, omit `viewports` and set only the typing case
to `{"anchor":"amount","states":["keyboardOpen","largeText"]}` inside
`visual.checkpoints`. Confirm the same real inset on both samples. A
hardware keyboard with no inset cannot verify that condition.

On a reproducible visual failure, compare independent alternatives with
`fp feature run plan.json --apply --team team.json --compare-repairs --repairs 2`.
Use a trusted local team, checkpoint every case and use assertions only.
The builder receives the original source for each proposal. With the
same screen open in distinct writer sessions for one checkout, add
`--name small --also pixel` to preflight and run. Read `targets` by
session and `comparison.candidates` for regressions. A regression on
one device rules out that proposal. Use `comparison.selected` only
after every session confirms it. Then run the full behavior plan
on each device with the selected source.

On a grid, anchor a checkpoint to an item in the first row. Compare
`measurements[].grid.visible` at matching widths and text scales.
For equally clean proposals the runner can prefer one retaining more
fully visible cells without a loss elsewhere. At large type, try placing
icons beside labels before reducing the number of rows. Preserve text
scaling and touch targets.

## Review a screen without keys

Run `audit_screen_health(designQuality: true)` at the target widths with
`condition: "current"`, then `"largeText"`. Follow `layoutHints` to the first
affected viewport and source. Check tight tile heights, narrow text columns,
selection labels that stop scaling and field insets. Preserve the user's
text size. Recheck the screen after opening an item or switching tabs.

For `gridSpace`, test the suggested row height and compare the complete
cell count at both text sizes. Recheck the longest label and avoid shrinking
text or tap targets. For `gridAlignment`, use the physical column from
the left and inspect the icon wrapper before adjusting padding.

In a repair comparison, check `designFit` when two candidates have the
same issue counts and grid capacity. A closer match to the saved project
styles can break the tie. Confirm the winning layout with the previews.

For repeated ListTiles, follow `rowAlignment` to the unusual title inset.
Check for intentional nesting. With `weakHierarchy`, compare the title
and subtitle. A larger value may deserve emphasis. With `cardStack`, try sharing a
surface for simple actions. Preserve meaningful sections and selection
cues. Compare the previews before keeping any change.

## Check the layout while the viewport is active

Use `visual.designSpec.composition` for up to eight checks in the same audit.
For example, with `"viewports":["phone","desktop"]`, use
`{"check":"start","keys":["city","country"],"at":"phone"}` when the fields
stack on phones and `{"check":"top","keys":["city","country"],"at":"desktop"}`
when they sit side by side. Use `gapX` or `gapY` with `dp` in reading order.
Use `maxWidth` with one key and `dp` for a constrained form. For `hierarchy`,
put keys directly on two plain Text widgets, heading first. Without `at` the
rule applies at every audited size. Use exact visible ValueKey strings.
Fix the measured difference at the reported source and recheck all sizes.

## Check the keyboard and large text

After typing, use `audit_screen_health(condition: "keyboardOpen", preview: true)`
with a `primaryAction` rule on the button. Check the measured device inset.
A Flutter preview omits system UI. For a desktop rehearsal use
`condition: "simulatedKeyboard"`. Inspect `condition: "largeText"` at 2×.
Match preview IDs to states and viewports. If restoration or measurement
is incomplete, inspect the app before retrying.

A feature plan with `visual.states: ["keyboardOpen","largeText"]` checks
both scales with the keyboard up. Without a real keyboard, choose
`["largeText","simulatedKeyboard"]` for independent checks. Avoid weakening
the checks or disabling text scaling to clear a failure.

## Prove the result

For example, to check that a change survives reopening a form, start
`verify_feature(feature: "Edit profile", criteria: ["Reopening shows the saved name"])`
and select `verify_feature(criterion: 1)`. On a test account, enter a
distinct value, save, wait for the success state and reopen the form.
Batch known steps with `execute_action_chain`. Read the returned route,
errors and controls before requesting another screen.

Check the actual reopened field with
`assert_widget(key: "displayName", text: "Ada", exact: true)`. A name
elsewhere on screen or the initial edit alone cannot prove persistence.
Use test data in a non-obscured field. Finish with
`verify_feature(finish: true)` and report any unchecked cases.
