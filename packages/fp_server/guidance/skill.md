---
name: flutterpilot
description: Inspect, drive and debug a running Flutter app through FlutterPilot's MCP tools — widget tree and screenshots, taps and text by key/selector/visible text, assertions, state injection, crash reports, visual regression, network mocking, performance profiling.
---

# FlutterPilot Agent Skill

Start with `get_app_summary` to see the running app and its capabilities.

## When to Use
- Tap, type and navigate by label or key.
- `fp check` replays saved flows headlessly after edits. Use `fp check --install` for a Stop hook. See `docs/flows.md`.
- **One call instead of several**: `tap_widget(waitFor: ...)`, `fill_form(submitWith: ...)` and `execute_action_chain` run multi-step actions in one turn.
- **Subtree scoping**: `get_widget_tree(rootKey: "form_id")` returns only one dialog or form.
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

// Save a passing chain with synthetic data for fp check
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

