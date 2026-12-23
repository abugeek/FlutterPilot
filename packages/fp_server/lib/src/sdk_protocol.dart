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
const sdkProtocol = 4;

/// What each protocol added, for an app whose SDK is older.
const protocolAdds = {
  2:
      'the screen after wait_for and navigate_to, and "still starting" '
      'in the summary and screenshot error',
  3: 'design inventory, project scale checks and floating button overlaps',
  4: 'visibility checks, field assertions, lossless wait labels and stage timings',
};

/// One line when the app's SDK ([app]) and this server differ, else null.
String? protocolNote(int app, {int server = sdkProtocol}) {
  if (app == server) return null;
  if (app > server) {
    return "The app's fp_sdk is newer than this server (protocol "
        '$app, server $server): the server may not know what the SDK '
        'offers. Rebuild the server ("flutterpilot mcp install") and '
        'restart the MCP client.';
  }
  final missing = [for (var v = app + 1; v <= server; v++) ?protocolAdds[v]];
  return "The app's fp_sdk is older than this server (protocol "
      '$app, server $server)'
      '${missing.isEmpty ? '' : ', so it lacks: ${missing.join('; ')}'}. '
      'Update the fp_sdk (and plugin) versions or git ref in the '
      "app's pubspec.yaml, then launch_app(relaunch: true).";
}

Map<String, String> waitLabels(Object? labels, int? version) {
  if (labels is! List || labels.isEmpty) return {};
  return (version ?? 0) >= 4
      ? {'anyOfJson': jsonEncode(labels)}
      : {'anyOf': labels.join(',')};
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
  final labels = args['anyOf'];
  if (labels is List) {
    if (labels.isEmpty || labels.any((v) => v is! String || v.trim().isEmpty)) {
      return 'Pass a nonempty list of labels to anyOf.';
    }
    if (legacy && labels.any((v) => v.toString().contains(','))) {
      return needsUpdate;
    }
  }
  if (tool == 'assert_widget' || tool == 'wait_for') {
    final key = args['key'] ?? args['target'] ?? args['selector'];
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
    if (tool == 'assert_widget' && key != null && args['text'] != null) {
      if (legacy) return needsUpdate;
      if (key.toString().trim().isEmpty ||
          args['enabled'] != null ||
          args['type'] != null) {
        return 'Use key and text to check a field value.';
      }
    }
    if (tool == 'assert_widget' && args['asserts'] is List) {
      for (final item in args['asserts'] as List) {
        if (item is! Map<String, dynamic> || item.containsKey('asserts')) {
          return 'Use one level of assertion maps.';
        }
        final issue = validateSdkArguments(tool, item, version);
        if (issue != null) return issue;
      }
    }
  }
  return null;
}
