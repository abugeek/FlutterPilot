## 0.2.2

- Version bump only: released together with fp_server 0.2.2.

## 0.2.1

- A tap that had to scroll to its button, and the last tap of `fill_form` or a
  chain, waits for a page that opens up to 0.3 s later. What scrolled or was
  typed before the tap was taken for its effect, so the page was missed.

## 0.2.0

- `headless.dart`: what a headless `launch_app` wraps the app's `main` in, with
  stand-ins for shared_preferences, secure storage, connectivity and
  package_info.
- Design audits recognize a 4dp grid that the app scales to the screen (×0.96)
  and no longer list every gap of it.
- An action does not call errors new that `get_errors` has shown.
- Design audits name a heading (an AppBar or dialog title, a `Semantics`
  header) smaller than the body text, and text under 10 sp.
- Health audits say when part of a screen has no layout after an error,
  instead of only what is wrong with the rest.
- Health audits report a control another control lies over in part, and, at a
  raised text size, text that keeps its own size.
- Colors outside the `ColorScheme` are listed once each with a count, the
  rarest first, so a one-off is not cut off by one used everywhere.
- A tap on something that is not there no longer turns the pages of a
  `PageView` or scrolls through a view that is built whole to look for it.
  `scroll_into_view` still turns pages.
- Mask `pin`, `otp` and `cvv` values, and a credential inside the value of
  another name (`Exception: /login?token=...`).
- A screen whose layout failed (a `ListView` with unbounded height) can still
  be inspected: the summary, widget tree, audit and taps answered with a null
  check error. What never got a layout is skipped.
- `visibility: "actionable"` accepts a key on a wrapper around the control
  (`AppButton(key: ...)`, a `NavigationDrawerDestination`).
- Protocol 3 collects app-defined spacing, typography, colors, radii and
  project-specific deviations during layout audits. Check text obscured by
  floating action buttons using laid-out text runs and hit testing.
- App summaries and health audits reuse the current frame's control list
  for both clipping and tap target checks.

## 0.1.0

- The device screen stays on while an agent drives the app (a real phone no
  longer dims and locks mid-test), and goes back to the OS timeout 10 minutes
  after the last call. Off with `--dart-define=FLUTTERPILOT_KEEP_AWAKE=false`.
- A hidden window with an animation on screen is redrawn at about 20 Hz
  between agent calls, not 60 Hz for the 30 s after each one (60 Hz stays
  for the 2 s after a call). On a spinner screen that measured 24% CPU
  before and 11% after.
- `FlutterPilot.protocol` and `ext.flutterpilot.protocol`: the contract with
  the server as a number, so each side can say when the other is older.
- A gesture handler around the whole screen that has the screen's controls
  inside it (tap outside to dismiss the keyboard, an idle timer) is no
  longer listed as a tappable element: it came first, labelled with every
  loose text on the screen. One with a key, or with nothing tappable inside,
  is still listed.
- `FlutterPilot.notOnScreenYet()`: why there is nothing to look at (no
  `runApp` yet, or no first frame); in the app summary as `starting` and in
  the screenshot error instead of "No RenderView".
- `ext.flutterpilot.screenNow`: the settled screen (route, tappable
  elements, new errors, a progress indicator showing) for the server's
  `wait_for` and `navigate_to` responses.
- `FlutterPilot.logStateChange` keeps what plugins report (it was a stub)
  in a 50-entry history, with `logStateDisposed` for a provider or bloc that
  is gone. Values are cut at 160 characters and credentials masked.
- `FormInspector`: a form field's shown error, or what its validator says
  about the current value without showing it.

- `StyleExplorer` (behind `inspect_widget(style: true)`) and
  `AppSettingsOverride.setKeyboardInset` (behind
  `set_app_settings(keyboardInset:)`).
- Fixed: a second `set_app_settings(textScale:)` did nothing while one was
  already applied (2, then 1.5, stayed at 2 until something else rebuilt the
  root MediaQuery).

- Call `FlutterPilot.initialize()` first in `main()`, before
  `WidgetsFlutterBinding.ensureInitialized()`: in debug and profile builds it
  then creates the binding (`FlutterPilotBinding`), whose messenger lets
  `mock_platform_channel` answer and list the app's plugin calls. With the
  old order everything else works as before. `PlatformChannelMocks` is the
  API behind the tool.
- `SqlSnapshot`: a SQLite database's rows as JSON and back, used by the
  Drift and sqflite plugins for scenarios.

- Fewer false alarms: the contrast audit skips a page that lies under an open
  dialog or sheet (it is dimmed on purpose), and a progress bar with a value
  (a gauge) no longer makes an action report "still loading".
- A label that only a container holds (a tap-to-dismiss detector over the
  whole page contains every label on screen) no longer resolves to that
  container: tapping "Inventory Tab 3 of 5" pressed whatever sat at the centre
  of the screen. A NavigationBar destination is found by the name the tappable
  list gives it.
- The contrast audit holds an icon to 3:1 (WCAG 1.4.11, graphics), not the
  4.5:1 of text, and says "an icon" in the finding.
- The reading-order audit no longer reports content scrolled below the screen
  followed by a bottom bar as a jump back up.
- Apps built on the separate `material_ui` / `cupertino_ui` packages (the
  same widgets as Flutter's under other classes): text fields are found by
  their label or hint, buttons by their tooltip, sliders and toggles are
  recognised, disabled controls are exempt from the contrast audit, and the
  test recorder sees their controls.
- `execute_action_chain` waits up to 3 s for a step's target to appear, so a
  tap that opens a page can be followed by a tap on that page.
- Typing into a target that holds several fields is refused instead of
  filling the first one.
- The reading-order audit no longer reports a second column as a jump back
  up the screen.
- Scrolling to a widget (scroll_into_view, and before a tap) pages through
  each list, including lazy, reversed, grid and nested horizontal lists,
  instead of swiping; a partial text match no longer stops the search
  ("Item 3" is not "Item 399"). `maxAttempts` is gone.
- Screenshots (and the contrast audit) capture the whole window: dialogs,
  menus and sheets on the root navigator were missing. The AI tap badge is
  removed a frame before the capture.
- Removed service extensions no FlutterPilot tool called: `getStreamLogs`,
  `clearStreamLogs`, `tapAt`, `jumpToScreen`, `getPerfMetrics`,
  `getDebugLogs`, `auditMemoryHealth`; and the `StreamInspector` and
  `MemoryAuditor` classes behind them.

- **`Type['key']` Selector Matching**: `_findSingleElementUnder` resolves
  `Type['key']` selectors (e.g. `TextField['checkout_name']`,
  `Checkbox['accept_terms']`) against the widget's key or semantics ID in
  addition to visible label text; `_isMatchingType` maps controls to their
  `*ListTile` wrappers (`CheckboxListTile`, `SwitchListTile`,
  `RadioListTile`).
- **Form Inspection**: `ext.flutterpilot.fillForm` tracks and reports
  unresolved field selectors in structured `failedFields`.

### Initial SDK features

- Initial release
- Core SDK with 20+ service extensions for AI-native Flutter introspection
- Widget tree capture with layout positions and source locations
- Screenshot capture as PNG
- Error interception and buffering
- Navigation stack tracking
- UI automation: tap, scroll, text entry
- Locale and theme override at runtime
- Performance metrics (FPS)
- Test recording and generation
- State inspection and injection via plugin system
