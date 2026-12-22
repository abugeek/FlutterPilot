---
name: fp-sdk-feature-review
description: Build or review a Flutter feature against the app's existing design and verify user outcomes in a running app with FlutterPilot.
---

# Review a Flutter feature

Call `get_app_summary()` for the current route, controls and errors. If a
tool is missing, check `get_app_summary(setup: true)` and the tool schema.
Use the connected app's actual keys and labels in place of the examples.

<!-- include: feature-review -->

## Match a neighboring screen

Pick an existing control with the same role and hierarchy. Use
`inspect_widget(key: "Edit profile", reference: true)` to locate its
implementation, surrounding padding, text style and fill. On older servers
use `inspect_widget(key: "Edit profile", style: true)`. Trace those values to
the shared component, theme or spacing tokens before adding a new style.
Include the app's disabled, loading and error behavior where applicable.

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
