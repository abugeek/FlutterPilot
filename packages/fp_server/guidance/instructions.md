Match the check to the change. Prove logic with a widget test and stop there. Use the app for what a test misses: layout, themes, plugins, async, flows across screens. Then start with get_app_summary. If idle with fp_sdk, call launch_app(device: "headless"). Without fp_sdk, inspect only.
- After edits: hot_reload, then one execute_action_chain ending in assert_widget. If a nearby flow could break, drive it before editing and add saveFlow: "checkout", includePrevious: true to the last chain to keep both for fp check. Use public labels and synthetic input ("sample" or 1–3 digits).
- <!-- include: finding-widgets -->
- <!-- include: batching -->
- Actions report route, changes, controls and errors. Read before rechecking.
- For UI work, inspect a related screen with audit_screen_health(designQuality: true, preview: true). Use screenshot: true on taps or review: true on chains or reloads. Check narrow widths and large type.
- Keep the app running. Use hot_reload(restart: true) for main() or static changes. Relaunch for pubspec.yaml, assets or native changes.
