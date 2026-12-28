## Building a feature

Define an observable outcome. On a related screen run
`audit_screen_health(conventions: true, preview: true)` for repeated styles
and sources. Reuse the theme and components in matching states.
Check scales with `audit_screen_health(designSpec: {"spacing":[6,12,24]})`.
Use `designSpec.composition` for relationships between visible keys,
e.g. `[{"check":"hierarchy","keys":["title","body"]}]`. Scope rules to a
viewport with `at`. See `fp feature patterns` for fieldPair, emptyState,
summaryRows, sectionStack and primaryAction. Review spacing and type hints first.
Use `screenshot: true` on `tap_widget`, `navigate_to`, `hot_reload` or
`execute_action_chain`. For an audit too use `review: true` on reloads or
chains. Check narrow widths. Use audit condition
`largeText` or `keyboardOpen` after typing. Verify fixes and measure with
`profile_action` in profile mode.
