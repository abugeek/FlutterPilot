---
name: fp-sdk-session-recovery
description: Resume interrupted FlutterPilot feature verification, reconcile uncertain writes, or coordinate agents sharing a running Flutter app.
---

# Recover a FlutterPilot session

## Identify the app and writer

Read `get_app_summary(setup: true)` and `list_connected_devices()`.
Check the active device, project and route against the handoff. Look up
the server's current tools before using session controls on an older build.

Use `list_connected_devices(writer: "status")` for this connection's role.
Keep reviewers on read-only inspection. The agent driving the app can use
`list_connected_devices(writer: "acquire")` on the intended device.
If another writer holds it, coordinate the handoff before driving the app.

## Recover evidence without replaying a write

Call `verify_feature(resume: true)` by itself. Match criterion numbers to
the original plan. Starting a new verification or selecting a criterion
again can discard prior evidence. If the checkpoint cannot be resumed,
inspect current state and report the gap.

If a write has an unknown outcome, inspect the affected record or request
receipt using authorized read-only tools. For example, check whether the
test order already exists under its unique reference. A timeout or a
missing confirmation screen alone cannot settle that question.

- When the effect is confirmed, use
  `verify_feature(resolve: "<ID>", outcome: "applied")` with the returned ID.
- When evidence rules out the write, use
  `verify_feature(resolve: "<ID>", outcome: "not_applied")`.
- If the outcome remains unclear, keep it unresolved and avoid replay.

Check the user-facing result separately. Continue only unfinished work and
close a completed run with `verify_feature(finish: true)`. Once writes finish,
use `list_connected_devices(writer: "release")` for handoff. Share the app,
device, route, criterion numbers and next safe check. Omit secrets.
