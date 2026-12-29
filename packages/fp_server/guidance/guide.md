# FlutterPilot — AI Agent Guide

Active app by default. Compare via `list_connected_devices`, `switch_device`,
`run_on_devices`.

## First steps
1. `get_app_summary` shows the route, controls, errors, logs and visibility. Add `setup: true` for connection and plugins.
2. `capture_screenshot` shows the Flutter view without the OS keyboard.
   After a plain full PNG, use `waitForChangeMs: 1500` at the same scale.
   An unchanged screen times out. Use 0 to skip duplicates once. Animation counts.
3. `get_widget_tree` shows keys and structure. Use `diff: true` for changes.
4. `inspect_widget(key | x,y)` locates the app source line and ancestor widgets.

Filter `get_interactive_elements(compact: true)` by `types` or `query`.
Repeat with `diff: true` to skip unchanged results.

## Acting
- <!-- include: finding-widgets -->
- <!-- include: batching -->
- `tap_widget(key | x,y)` supports double, long and secondary taps and `waitFor`. Use a key to dismiss a covering keyboard. `get_app_summary` gives its bounds.
- `enter_text(key, text)` sets a field. Pass "" to clear or `press_key("enter")` to submit.
- `press_key(key)` handles Tab, Escape, arrows and shortcuts. Back dismisses the Android keyboard first and never quits at root.
- `fill_form(fields, submitWith)` — several fields (+ checkboxes) in one call
- `execute_action_chain(steps)` takes `[{tool, arguments}]`. Add `saveFlow: "search"` with `assert_widget` to save a passing chain for `fp check`. Use test data.
- `gesture_widget(key, gesture)` - swipe (direction, distance), drag (fromKey, toKey), pinch (scale), focus, slide (value); `scroll_into_view`, `toggle_checkbox` (also a checkbox inside a tappable row)
- `navigate_to(route)` — jump to a route (action push/replace with go_router; deepLink:true)
Read route, diff and controls before rechecking.

## Waiting and checking
- `wait_for(key | route | animations | state+expectedValue | frames)` — poll, never sleep
- `assert_widget(text | key [+enabled] | type+count)` — milliseconds, against the running app
- `compare_screenshot(name, save:true)` then `compare_screenshot(name)` — visual regression
- `audit_screen_health` — overflows and small tap targets (with `set_app_settings(textScale: 2)`)

## Reading state
- `get_errors` (report:true: full crash report), `get_debug_logs` (clear:true)
- `get_navigation_stack` — routes (go_router: params, routes:true, history:true)
- `get_state` / `set_state` use Riverpod and Bloc plugins. `get_state(history: true)` lists changes, creation, disposal and navigation in order.
- `get_network_logs` and `mock_http_response` use Dio. `simulate_network` supports package:http, dart:io and Dio.
- `mock_platform_channel` lists native calls with no arguments. Mock a reply or deliver an event such as a barcode scan.
- `get_http_profile` — any dart:io client (clear:true for a baseline)
- storage: `exec_sql_query`, `get_shared_preferences`, `get_hive_contents`, `get_secure_storage`

## Changing how the app renders
- `set_app_settings` — theme, locale, textScale, keyboardInset (lay out as with an open keyboard), orientation, windowSize, debugPaint, repaintRainbow, slowAnimations
- `inspect_widget(key, style: true)` measures typography, padding, fills, borders and radii against a design spec.

## Performance
- `profile_frame_budget` — p50/p90/p99 build/raster, jank
- `profile_action(tool, arguments)` — CPU profile of one action: the app functions it ran (self/total ms, file:line), and for janky frames build/layout/paint/raster and the app widgets that rebuilt
- `get_memory_details` (classes:true: top classes by heap) — compare before/after a screen for leaks

<!-- include: feature-review -->

## After editing

Check `get_errors`. Use `hot_reload(restart: true)` for main() or static changes.
Keep the app running. Relaunch for pubspec.yaml, native changes, assets or build mode.
