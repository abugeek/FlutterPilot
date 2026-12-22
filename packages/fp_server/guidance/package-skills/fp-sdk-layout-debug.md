---
name: fp-sdk-layout-debug
description: Diagnose Flutter overflow, clipping, spacing and controls hidden by a keyboard or responsive layout using FlutterPilot on a running screen.
---

# Diagnose a broken Flutter layout

1. Reproduce the failing state. Read `get_app_summary()` for the route,
   controls and errors. Use `get_errors(report: true)` for an overflow's
   source location. Keep the failing data, text scale and keyboard state.
2. In debug mode, inspect the affected control with
   `inspect_widget(key: "save", layout: true, style: true)`. For a widget
   without a selector, use a logical point from `capture_screenshot()`
   with `inspect_widget(x: 120, y: 260, layout: true)`.
3. Follow the ancestor constraints to the first parent that imposes an
   impossible size. For a tight row, compare the width left after fixed
   children and padding with the text's minimum width. Preserve readable
   type and touch targets. Let text wrap, collapse secondary content or
   scroll the form as the app's design allows.
4. Exercise both sides of the app's actual layout transition. For example,
   `audit_screen_health(breakpoints: {"widths":[650,700],"inset":304,"keys":["save"]})`
   checks a submit control around a breakpoint. Replace the example
   widths, keyboard inset and key. Check which sizes actually ran.
   If this option is unavailable, try
   `audit_screen_health(keyboardInset: 304)` at the failing size.
5. Use `hot_reload(review: true)`, then repeat the failing case and a
   neighboring size. Check `assert_widget(key: "save", visibility: "actionable")`
   when submission should be enabled. If it fails, check form validation
   and overlap. A control in the tree can still be unreachable.

Verify native keyboard behavior on a device when it matters. A simulated
inset checks layout only. Restore any settings changed manually.
