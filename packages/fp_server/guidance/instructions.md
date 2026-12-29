FlutterPilot drives a running Flutter app in debug or profile mode.
- Start with get_app_summary for route, controls, errors and capabilities. Use launch_app if needed ("headless": no window). Without fp_sdk, inspection only.
- <!-- include: finding-widgets -->
- <!-- include: batching -->
- Actions return route, widget changes, controls and errors. Read them before rechecking. Verify outcomes with assert_widget or wait_for.
- For UI work, match the brief and app theme. Inspect a related screen with audit_screen_health(designQuality: true, preview: true). Add screenshot: true to tap_widget, navigate_to, execute_action_chain or hot_reload. For a design audit too use review: true on chains or reloads. Check narrow widths and large type.
- Keep the app running. After Dart edits use hot_reload, then check errors; after the last one, look at the changed screen before you say it is done. hot_reload(restart: true) resets state and reruns main(). Use launch_app(relaunch: true) for pubspec.yaml, assets or native changes.
