Start with get_app_summary. If idle with fp_sdk, call launch_app(device: "headless"). Without fp_sdk, inspect only.
- Before editing, drive a nearby transaction that must keep working. End with assert_widget. Edit, hot_reload, then check the new result in execute_action_chain ending with assert_widget. Add saveFlow: "checkout", includePrevious: true to this last chain to replay and save both for fp check. Use public labels and synthetic input ("sample" or 1–3 digits). Run fp check.
- <!-- include: finding-widgets -->
- <!-- include: batching -->
- Actions report route, changes, controls and errors. Read before rechecking.
- For UI work, inspect a related screen with audit_screen_health(designQuality: true, preview: true). Use screenshot: true on taps or review: true on chains or reloads. Check narrow widths and large type.
- Keep the app running. Use hot_reload(restart: true) for main() or static changes. Relaunch for pubspec.yaml, assets or native changes.
