## Building a feature

Start with the user task and an observable outcome. Inspect a related screen with
`audit_screen_health(designQuality: true, preview: true)`. Reuse the app's theme
and components. Plan spacing, hierarchy, color and the primary action.
Check approved scales with `audit_screen_health(designSpec: {"spacing":[6,12,24]})`.
Use `designSpec.composition` for required relationships between visible keys,
e.g. `[{"check":"hierarchy","keys":["title","body"]}]`. Scope a rule with
`at` when it only applies to one requested viewport. Review suggested gaps
and heading roles against the app before changing them.
Use `hot_reload(review: true)` after edits or add `review: true` to
`execute_action_chain` for a screenshot and audit. Inspect narrow widths,
large text and failure states. Assert the outcome, fix and repeat. Use
`profile_action` in profile mode to verify timing.
