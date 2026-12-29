/// Notices an agent driving the app one call at a time and says once that
/// the steps can go in one call. In field sessions tap_widget was followed
/// by another tap_widget 152 times and by wait_for 57 times, against 100
/// execute_action_chain calls: each pair is a round trip an agent turn long.
class BatchNudge {
  /// Tools execute_action_chain can run as steps.
  static const singleSteps = {
    'tap_widget',
    'enter_text',
    'press_key',
    'toggle_checkbox',
    'scroll_into_view',
    'wait_for',
    'assert_widget',
    'mock_http_response',
    'mock_platform_channel',
    'simulate_network',
    'set_app_settings',
  };

  /// The run of single steps that gets the tip, and how many more before it
  /// is said again.
  static const first = 3;
  static const again = 12;

  var _streak = 0;
  String? _canIncludeShot;
  int _separateShots = 0;

  /// Call for every tool call an agent makes, in order. Returns the tip to
  /// append to this call's response, or null.
  String? after(String tool, {required bool isError, Map args = const {}}) {
    // A crop, a labeled image or a change wait needs its own call.
    // Offer the shortcut once, after two plain action → image pairs.
    final previous = _canIncludeShot;
    _canIncludeShot =
        !isError &&
            args['screenshot'] != true &&
            args['review'] != true &&
            const {
              'execute_action_chain',
              'tap_widget',
              'navigate_to',
              'get_interactive_elements',
              'wait_for',
            }.contains(tool)
        ? tool
        : null;
    if (!singleSteps.contains(tool)) {
      _streak = 0;
      if (tool == 'capture_screenshot' &&
          !isError &&
          args.isEmpty &&
          previous != null &&
          ++_separateShots == 2) {
        return 'Next time, $previous(..., screenshot: true) includes a screenshot.';
      }
      return null;
    }
    // A failed step is the agent finding its way, not a known sequence.
    if (isError) {
      _streak = 0;
      return null;
    }
    _streak++;
    if (_streak != first && (_streak - first) % again != 0) return null;
    return '$_streak single steps in a row. Batch known steps with '
        'execute_action_chain(steps: [...]), fill_form or tap_widget(waitFor: ...).';
  }
}
