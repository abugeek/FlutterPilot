import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Old SDKs, mixed batches and incomplete responses fail closed.
bool approvedRecording(Object? verdict, int count) =>
    verdict is Map &&
    verdict['recordableText'] == true &&
    verdict['passed'] == true &&
    verdict['completedSteps'] == count &&
    verdict['totalSteps'] == count;

// Session arguments are saved locally, before MCP output redaction.
// Reject recognizable credentials even in route queries and mock bodies.
final _credential = RegExp(
  r'\b(bearer|basic|token)\s+\S+|\beyJ[\w-]+\.[\w-]+\.[\w-]+|'
  r"""(passw(or)?d|passcode|passphrase|pwd|secret|token|api[_-]?key|"""
  r"""access[_-]?key|private[_-]?key|authorization|cookie|session[_-]?id|"""
  r"""credential|jwt|auth|(?:\b|[_.-])(pin|otp|cvv2?|cvc))["']?\s*[:=]""",
  caseSensitive: false,
);

/// Refuse unsupported step shapes before dispatch.
List recordingSteps(String tool, Map arguments) {
  final steps = tool == 'execute_action_chain'
      ? (arguments.length == 1 ? arguments['steps'] : null)
      : [
          {'tool': tool, 'arguments': arguments},
        ];
  if (steps is! List || steps.isEmpty) {
    throw StateError(
      'Record a plain list of steps without rows or export options.',
    );
  }
  for (final step in steps) {
    if (step is! Map ||
        step.keys.any((k) => k != 'tool' && k != 'arguments') ||
        !const {
          'tap_widget',
          'enter_text',
          'press_key',
          'scroll_into_view',
          'gesture_widget',
          'toggle_checkbox',
          'navigate_to',
          'assert_widget',
          'wait_for',
          'mock_http_response',
          'mock_platform_channel',
          'simulate_network',
          'set_app_settings',
        }.contains(step['tool']) ||
        step['arguments'] is! Map) {
      throw StateError('Record simple chain steps without forms.');
    }
    final a = step['arguments'] as Map;
    if (_credential.hasMatch('$a')) {
      throw StateError(
        'Use synthetic data without credentials in recorded flows.',
      );
    }
    if (a['screenshot'] == true ||
        a.containsKey('ref') ||
        a.containsKey('mark') ||
        RegExp(
          r'^(?:#|mark:?)\d+$',
          caseSensitive: false,
        ).hasMatch('${a['key']}') ||
        step['tool'] == 'enter_text' &&
            (a['text'] is! String ||
                a.keys.any((k) => k != 'key' && k != 'text')) ||
        step['tool'] == 'press_key' &&
            (a.length != 1 ||
                !const {'enter', 'tab', 'escape', 'back'}.contains(a['key']))) {
      throw StateError(
        'Use stable selectors, simple enter_text and named control keys.',
      );
    }
  }
  return steps;
}

/// Append only at explicit request. Keep a hand-edited clock and scenario.
void appendFlowSteps(File file, List steps) {
  final flows = file.parent;
  final cache = Directory(p.join(flows.parent.parent.path, '.dart_tool'));
  final lock = File(p.join(cache.path, 'flutterpilot_record.lock'));
  for (final entry in [file, flows, flows.parent, cache, lock]) {
    if (FileSystemEntity.isLinkSync(entry.path)) {
      throw StateError('Cannot record through a symbolic link.');
    }
  }
  // Lock a stable file, not the JSON inode replaced by rename.
  cache.createSync(recursive: true);
  final lease = lock.openSync(mode: FileMode.append);
  try {
    lease.lockSync(FileLock.blockingExclusive);
    final existing = file.existsSync()
        ? jsonDecode(file.readAsStringSync())
        : [];
    final plan = existing is List ? {'steps': existing} : existing as Map;
    (plan['steps'] as List).addAll(steps);
    flows.createSync(recursive: true);
    final temp = File('${file.path}.$pid.tmp')..createSync(exclusive: true);
    try {
      temp.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(plan)}\n',
      );
      temp.renameSync(file.path);
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  } finally {
    lease.closeSync();
  }
}
