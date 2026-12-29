---
name: flutterpilot
description: Drive, inspect and test a running Flutter app with FlutterPilot MCP.
---

# FlutterPilot Agent Skill

Match the check to the change. Prove logic with a widget test and stop there.
Use the app for what a test misses: layout, themes, plugins, async and flows
across screens. Start with `get_app_summary`. If idle with fp_sdk, call
`launch_app(device: "headless")`. After edits, `hot_reload`, then run one
`execute_action_chain` ending in `assert_widget`. If a nearby flow could break,
drive it before editing and set `saveFlow: "search", includePrevious: true` on
the last chain to replay and keep both. Use public labels and synthetic input
(`sample` or 1–3 digits). `fp check` runs saved flows.

## When to Use
- `fp explore [--scenario NAME]` finds failures in trusted test apps. `--save-flows` keeps journeys after 3 fresh passes. Only SDK HTTP is guarded.
- `tap_widget(waitFor: ...)`, `fill_form(submitWith: ...)` and `execute_action_chain` run multi-step actions in one turn.
- `get_interactive_elements(compact: true)` omits geometry and source paths. Filter by `types` or `query`. Repeat with `diff: true` to skip an unchanged list.
- **State Injection**: Seeding Riverpod/Bloc state directly (`set_state`).
- **Crash Reports**: the exception, the failing source location, route and recent requests (`get_errors(report: true)`).
- Check heap use and top Dart classes with `get_memory_details(classes: true)`.
- **Visual regression**: `compare_screenshot(name, save: true)`, then `compare_screenshot(name)` — changed % and a diff image with changes in magenta.

---

<!-- include: feature-review -->

## Tool Cheat Sheet for AI Agents

### 1. Fast UI Reconnaissance (Minimal Tokens)
```json
// The app's own widgets, layout wrappers pruned
call_tool("get_widget_tree", {"compact": true})

// Only one dialog, form, or bottom sheet
call_tool("get_widget_tree", {"rootKey": "login_form", "compact": true})

// After a plain full PNG at the same scale, skip a duplicate (0) or wait for change (ms)
call_tool("capture_screenshot", {"waitForChangeMs": 0})
```

### 2. High-Speed UI Driving & Composite Macros
```json
// Tap, then wait until the next screen's widget appears
call_tool("tap_widget", {
  "key": "Button['Log In']",
  "waitFor": "home_dashboard",
  "timeoutMs": 5000
})

// Fill fields and submit in one call
call_tool("fill_form", {
  "fields": {"TextField['Email']": "alice@example.com"},
  "submitWith": "Button['Continue']"
})

// Save a standalone chain
call_tool("execute_action_chain", {
  "saveFlow": "search",
  "steps": [
    {"tool": "enter_text", "arguments": {"key": "Search", "text": "sample"}},
    {"tool": "press_key", "arguments": {"key": "enter"}},
    {"tool": "wait_for", "arguments": {"key": "Sample result"}},
    {"tool": "assert_widget", "arguments": {"text": "Sample result", "exact": true}}
  ]
})
```

### 3. State Management & Atomic Seeding
```json
// Several Riverpod / Bloc states at once (names from get_state)
call_tool("set_state", {
  "states": {
    "themeProvider": "dark",
    "isLoggedIn": true,
    "userProfile": {"name": "Alice", "role": "admin"}
  }
})

```

### 4. Continuous Diagnostics & Performance
```json
// Inspect memory details (heap used, capacity, external memory)
call_tool("get_memory_details", {})

// Frame timing: p50/p90/p99, build vs raster, jank
call_tool("profile_frame_budget", {})

// DevTools Network tab: status, timing, sizes for any HTTP client
call_tool("get_http_profile", {"limit": 20})

// Inspect deduplicated recent errors
call_tool("get_errors", {})
```

