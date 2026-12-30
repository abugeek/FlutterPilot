/// The contract between this server and the fp_sdk inside the
/// app, as a number both sides carry: the app's SDK is pinned in its
/// pubspec and the server is a compiled binary, so one is often older than
/// the other, and package versions don't move with every change.
///
/// Raise [sdkProtocol] and `FlutterPilot.protocol` (fp_sdk)
/// together whenever the server starts relying on something new in the SDK,
/// and say in [protocolAdds] what an app without it misses.
library;

import 'dart:convert';

/// What this server was built for.
const sdkProtocol = 6;

/// What each protocol added, for an app whose SDK is older.
const protocolAdds = {
  2:
      'the screen after wait_for and navigate_to, and "still starting" '
      'in the summary and screenshot error',
  3: 'design inventory, project scale checks and floating button overlaps',
  4: 'visibility checks, field assertions, lossless wait labels and stage timings',
  5: 'headless exploration and regression checks',
  6: 'visible labels and source locations after a failed check',
};

/// One line when the app's SDK ([app]) and this server differ, else null.
String? protocolNote(int app, {int server = sdkProtocol}) {
  if (app == server) return null;
  if (app > server) {
    return "The app's fp_sdk is newer than this server (protocol "
        '$app, server $server): the server may not know what the SDK '
        'offers. Update it ("fp upgrade" in the app folder) and '
        'restart the MCP client.';
  }
  final missing = [for (var v = app + 1; v <= server; v++) ?protocolAdds[v]];
  return "The app's fp_sdk is older than this server (protocol "
      '$app, server $server)'
      '${missing.isEmpty ? '' : ', so it lacks: ${missing.join('; ')}'}. '
      'Run "fp upgrade" in the app folder, then launch_app(relaunch: true).';
}

Map<String, String> waitLabels(Object? labels, int? version) {
  if (labels is! List || labels.isEmpty) return {};
  return (version ?? 0) >= 4
      ? {'anyOfJson': jsonEncode(labels)}
      : {'anyOf': labels.join(',')};
}

const _targets = ['key', 'target', 'selector', 'identifier'];

String? widgetTarget(Map<String, dynamic> args) {
  for (final name in _targets) {
    if (args[name] != null) return args[name].toString();
  }
  return null;
}

/// Validate before dispatch, including actions with a postcondition. An old
/// app would split a comma or ignore a field, producing a false success.
String? validateSdkArguments(
  String tool,
  Map<String, dynamic> args,
  int? version,
) {
  const needsUpdate =
      'This check needs fp_sdk protocol 4. Update the app SDK and relaunch before acting.';
  final legacy = (version ?? 0) < 4;
  // The SDK writes a complete TextEditingValue even in chains. Pretending
  // to append here would silently destroy the previous field contents.
  if (tool == 'enter_text' &&
      (args['clearFirst'] == false ||
          args['clear_first']?.toString() == 'false')) {
    return 'enter_text replaces the entire field. Pass the complete value or use press_key for individual edits.';
  }
  if (const {
    'tap_widget',
    'enter_text',
    'scroll_into_view',
    'toggle_checkbox',
  }.contains(tool)) {
    final key = widgetTarget(args);
    if (tool == 'toggle_checkbox' && (key == null || key.isEmpty)) {
      return 'toggle_checkbox needs a key.';
    }
    if (_targets.any((k) => args[k] != null && args[k].toString() != key) ||
        (tool == 'tap_widget' &&
            key != null &&
            args['text'] != null &&
            args['text'] != key)) {
      return 'Use one widget key or selector per action.';
    }
    if (tool == 'tap_widget' || tool == 'enter_text') {
      final selectors = [
        if (key != null || tool == 'tap_widget' && args['text'] != null) 'key',
        if (args['type'] != null) 'type',
        if (args['ref'] != null) 'ref',
        if (args['mark'] != null) 'mark',
        if (args['semanticsId'] != null) 'semanticsId',
        if (args['x'] != null || args['y'] != null) 'coordinates',
      ];
      if (selectors.length > 1) return 'Use one of ${selectors.join(', ')}.';
    }
  }
  final labels = args['anyOf'];
  final waiting = tool == 'wait_for';
  final target = waiting ? widgetTarget(args) : args['waitFor'];
  if (target is String && target.trim().isEmpty) {
    return 'Use a nonempty ${waiting ? 'key' : 'waitFor'} label.';
  }
  if (tool == 'scroll_into_view' &&
      args['fraction'] != null &&
      (args['tap'] == true || target != null || labels != null)) {
    return 'Use fraction alone. Put the tap or wait in a separate step.';
  }
  // The SDK picks anyOf over selector, and failureKey alone has no
  // success path. Refuse before an action (including an earlier step).
  if (target != null && labels != null) {
    return 'Use either ${waiting ? 'key' : 'waitFor'} or anyOf. For both, use separate wait_for steps.';
  }
  if (args['failureKey'] != null && target == null && labels == null) {
    return 'failureKey needs ${waiting ? 'key' : 'waitFor'} or anyOf to succeed.';
  }
  if (waiting) {
    final widget = target != null || labels != null;
    final conditions = [
      if (widget) 'widget',
      if (args['route'] != null) 'route',
      if (args['state'] != null) 'state',
      if (args['animations'] == true) 'animations',
      if (args['frames'] != null) 'frames',
    ];
    if (conditions.isEmpty) {
      return 'Say what to wait for: key, anyOf, route, animations: true, state or frames.';
    }
    if (conditions.length > 1) {
      return 'Use separate wait_for steps in execute_action_chain for ${conditions.join(' and ')}.';
    }
    if (!widget && args['gone'] == true) return 'gone needs key or anyOf.';
    if (args['expectedValue'] != null && args['state'] == null) {
      return 'expectedValue needs state.';
    }
  }
  if (labels is List) {
    if (labels.isEmpty || labels.any((v) => v is! String || v.trim().isEmpty)) {
      return 'Pass a nonempty list of labels to anyOf.';
    }
    if (legacy && labels.any((v) => v.toString().contains(','))) {
      return needsUpdate;
    }
  }
  if (tool == 'assert_widget' || tool == 'wait_for') {
    final key = widgetTarget(args);
    final mode = args['visibility'];
    if (mode != null) {
      if (!const {'present', 'visible', 'actionable'}.contains(mode) ||
          (key == null && args['text'] == null && labels == null) ||
          args['enabled'] != null ||
          args['count'] != null) {
        return 'Use visibility (present, visible or actionable) with a widget key, text or anyOf.';
      }
      if (legacy) return needsUpdate;
    }
    if (_targets.any(
      (name) => args[name] != null && args[name].toString() != key,
    )) {
      return 'Use one widget key per ${waiting ? 'wait' : 'assertion'}.';
    }
    if (tool == 'assert_widget') {
      if (key == null &&
          args['text'] == null &&
          args['asserts'] == null &&
          args['type'] == null &&
          args['count'] == null) {
        return 'Say what to check: text, key or type and count.';
      }
      // The in-app path and standalone handler choose checks in different
      // orders. Refuse a mixture before either can discard an expectation.
      if (args['asserts'] is List &&
          (args.length != 1 || (args['asserts'] as List).isEmpty)) {
        return 'Use a nonempty asserts list on its own.';
      }
      if (args['type'] != null || args['count'] != null) {
        if (args['type'] == null || args['count'] == null || args.length != 2) {
          return 'Use type and count together as a separate check.';
        }
      }
      if (args['enabled'] != null && (key == null || args['text'] != null)) {
        return 'Check enabled with a key separately from text.';
      }
    }
    if (tool == 'assert_widget' && key != null && args['text'] != null) {
      if (legacy) return needsUpdate;
      if (key.toString().trim().isEmpty) {
        return 'Use key and text to check a field value.';
      }
    }
    if (tool == 'assert_widget' && args['asserts'] is List) {
      for (final item in args['asserts'] as List) {
        if (item is! Map<String, dynamic> || item.containsKey('asserts')) {
          return 'Use one level of assertion maps.';
        }
        // The compact batch schema accepts arbitrary JSON objects.
        if (item.keys.any(
              (k) => !const {
                ..._targets,
                'text',
                'exact',
                'enabled',
                'type',
                'count',
                'visibility',
              }.contains(k),
            ) ||
            (item.containsKey('enabled') && item['enabled'] is! bool) ||
            (item.containsKey('exact') && item['exact'] is! bool)) {
          return 'Use assertion parameters and boolean enabled/exact in asserts.';
        }
        final issue = validateSdkArguments(tool, item, version);
        if (issue != null) return issue;
      }
    }
  }
  return null;
}
