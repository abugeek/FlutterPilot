import 'dart:convert';

import 'smoke.dart';

typedef _Json = Map<String, dynamic>;
typedef _Change = ({String tool, _Json setup, _Json undo});
typedef _Phase = ({
  String name,
  List<_Change> changes,
  List steps,
  bool review,
});

/// Only the app can distinguish a covered control from a missing one.
/// Keep the advice local so the worker does not rely on app-supplied prose.
const assertionAdvice = {
  'keyboardCovered':
      'The keyboard covers this target. Check the layout with the keyboard open. Keep the action reachable above the inset.',
  'loading':
      'A progress indicator was visible at the failed check. Wait for the expected result and verify it before editing or repeating an action.',
  'ambiguous':
      'Several controls match. Select a unique key before changing code.',
  'notFound':
      'No exact target on this screen. Check the route and selector before changing the widget.',
  'notVisible':
      'The widget exists but is hidden or clipped. Check its constraints and scroll position.',
  'notActionable':
      'The widget is visible. Check whether it is enabled, hittable and interactive.',
  'valueMismatch':
      'The selected widget did not match the expected value. Check the field binding and expected format.',
  'enabledMismatch':
      'The control has the wrong enabled state. Check the validator and when the UI rebuilds.',
  'countMismatch':
      'The visible widget count differs. Check repeated items, filters and scroll position.',
  'textNotVisible':
      'The expected text was not visible. Check the screen, locale and exact text.',
};

const fixtureActions = {
  'tap_widget',
  'enter_text',
  'press_key',
  'scroll_into_view',
  'gesture_widget',
  'toggle_checkbox',
  'fill_form',
  'navigate_to',
  'assert_widget',
  'wait_for',
};

void _require(bool ok, String message) {
  if (!ok) throw FormatException(message);
}

_Json _object(Object? input, Set<String> keys, String where) {
  if (input is! _Json || input.keys.any((key) => !keys.contains(key))) {
    throw FormatException(
      'Invalid $where. Allowed fields are ${keys.join(", ")}.',
    );
  }
  return input;
}

bool _range(Object? value, num min, num max) =>
    value is num && value.isFinite && value >= min && value <= max;

List<_Change> _setup(_Json phase, String restoreTheme) {
  final changes = <_Change>[];
  if (phase.containsKey('settings')) {
    final defaults = <String, dynamic>{
      'theme': restoreTheme,
      'locale': 'system',
      'textScale': 0,
      'keyboardInset': 0,
    };
    final settings = _object(
      phase['settings'],
      defaults.keys.toSet(),
      'settings',
    );
    _require(settings.isNotEmpty, 'No settings were specified.');
    for (final MapEntry(key: k, value: v) in settings.entries) {
      final valid = switch (k) {
        'theme' => v == 'light' || v == 'dark',
        'locale' =>
          v is String &&
              RegExp(r'^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8}){0,2}$').hasMatch(v),
        'textScale' => _range(v, 0.5, 4),
        'keyboardInset' => _range(v, 0, 1200),
        _ => false,
      };
      _require(valid, 'Unsupported setting or value for $k.');
      changes.add((
        tool: 'set_app_settings',
        setup: {k: v},
        undo: {k: defaults[k]},
      ));
    }
  }
  if (phase.containsKey('network')) {
    final network = phase['network'];
    _require(
      const {'offline', 'slow_3g', 'fast_4g'}.contains(network),
      'Unknown network preset.',
    );
    changes.add((
      tool: 'simulate_network',
      setup: {'condition': network},
      undo: {'restore': true},
    ));
  }
  if (phase.containsKey('mocks')) {
    final mocks = phase['mocks'];
    if (mocks is! List || mocks.isEmpty || mocks.length > 8) {
      throw const FormatException('Expected 1–8 mocks.');
    }
    final patterns = <String>[];
    for (final item in mocks) {
      final mock = _object(item, {
        'urlPattern',
        'statusCode',
        'body',
        'error',
        'delayMs',
      }, 'HTTP mock');
      final pattern = mock['urlPattern'];
      if (pattern is! String ||
          pattern.trim().isEmpty ||
          pattern.length > 512 ||
          patterns.any((p) => pattern.contains(p) || p.contains(pattern))) {
        throw const FormatException(
          'Use distinct, non-overlapping URL substrings.',
        );
      }
      patterns.add(pattern);
      final status = mock['statusCode'];
      final delay = mock['delayMs'];
      _require(
        !mock.containsKey('delayMs') || delay is int && _range(delay, 0, 60000),
        'Invalid mock delay.',
      );
      if (mock.containsKey('error')) {
        _require(
          const {'connection', 'timeout'}.contains(mock['error']) &&
              !mock.containsKey('statusCode') &&
              !mock.containsKey('body'),
          'Use error or an HTTP response.',
        );
      } else {
        _require(
          status is int && _range(status, 100, 599),
          'Invalid HTTP status code.',
        );
        if (mock.containsKey('body')) {
          _require(mock['body'] is String, 'Mock body must be a JSON string.');
          jsonDecode(mock['body']);
        }
      }
      changes.add((
        tool: 'mock_http_response',
        setup: mock,
        undo: {'urlPattern': pattern, 'clear': true},
      ));
    }
  }
  return changes;
}

/// Parse every phase before the first MCP call. Setup and cleanup have their
/// own allowlist. The server still preflights every action chain itself.
/// Validate all phases before running a builder or touching the app.
void validateFixture(Object? input) {
  _parse(input);
}

List<_Phase> _parse(Object? input) {
  final spec = _object(input, {'cases', 'restoreTheme'}, 'fixture');
  final cases = spec['cases'];
  final restoreTheme = spec['restoreTheme'] ?? 'light';
  _require(
    restoreTheme == 'light' || restoreTheme == 'dark',
    'Invalid restoreTheme.',
  );
  if (cases is! List || cases.isEmpty || cases.length > 12) {
    throw const FormatException('Expected 1–12 cases.');
  }
  final phases = <_Phase>[];
  final names = <String>{};
  var totalSteps = 0;
  void add(Object? raw, {String? retryOf}) {
    final phase = _object(raw, {
      'settings',
      'network',
      'mocks',
      'steps',
      'review',
      if (retryOf == null) ...['name', 'retry'],
    }, 'case');
    final name = retryOf == null ? phase['name'] : '$retryOf (retry)';
    if (name is! String ||
        name.trim().isEmpty ||
        name.length > 96 ||
        !names.add(name)) {
      throw const FormatException('Use a distinct, short case name.');
    }
    final steps = phase['steps'];
    if (steps is! List || steps.isEmpty || steps.length > 32) {
      throw const FormatException('Expected 1–32 steps per phase.');
    }
    totalSteps += steps.length;
    _require(totalSteps <= 128, 'Maximum 128 total steps.');
    for (final item in steps) {
      final step = _object(item, {'tool', 'arguments'}, 'fixture step');
      _require(
        fixtureActions.contains(step['tool']) && step['arguments'] is _Json,
        'Use UI actions or checks with an arguments object.',
      );
    }
    _require(
      steps.last['tool'] == 'assert_widget',
      'End each phase with assert_widget.',
    );
    _require(
      !phase.containsKey('review') || phase['review'] is bool,
      'review must be a boolean.',
    );
    phases.add((
      name: name,
      changes: _setup(phase, restoreTheme),
      steps: steps,
      review: phase['review'] == true,
    ));
    if (phase.containsKey('retry')) add(phase['retry'], retryOf: name);
  }

  for (final raw in cases) {
    add(raw);
  }
  return phases;
}

/// The settings tool can report a skipped or clamped setting without an MCP
/// error. Accept only an explicit success for each individual override.
bool _confirmed(String tool, _Json args, McpAnswer result) {
  if (result.isError) return false;
  if (tool == 'set_app_settings') return result.text.startsWith('✓ ');
  final data = jsonDecode(result.text);
  if (data is! Map || data['status'] != 'success') return false;
  if (tool == 'simulate_network') {
    return args['restore'] == true
        ? data['restored'] == true && data['condition'] == 'normal'
        : data['condition'] == args['condition'];
  }
  if (args['clear'] == true) return data['remaining'] is int;
  return data['urlPattern'] == args['urlPattern'] &&
      (args['error'] != null
          ? data['failsWith'] == args['error']
          : data['statusCode'] == args['statusCode']);
}

typedef FixtureCall = Future<McpAnswer> Function(String tool, _Json args);

/// Worker-owned to keep cleanup running even if the shell client disconnects.
Future<McpAnswer> runFixture(
  Object? input, {
  required FixtureCall call,
  required Future<Set<String>> Function() tools,
  // Inspect a successful phase before its temporary settings are restored.
  // A missing measurement must stop later actions, but never skip cleanup.
  Future<bool> Function(String name)? checkpoint,
}) async {
  final List<_Phase> phases;
  try {
    phases = _parse(input);
  } on FormatException catch (e) {
    return McpAnswer(true, 'Invalid fixture. ${e.message}', []);
  }
  final first = await call('get_app_summary', {});
  if (first.isError || first.structured?['connected'] != true) {
    return McpAnswer(true, 'Fixture requires a connected Flutter app.', []);
  }
  final missing = {
    'execute_action_chain',
    for (final phase in phases) ...[
      for (final change in phase.changes) change.tool,
      for (final step in phase.steps) step['tool'] as String,
    ],
  }.difference(await tools());
  if (missing.isNotEmpty) {
    return McpAnswer(
      true,
      'Unavailable tools: ${missing.join(", ")}. No fixture changes sent.',
      [],
    );
  }

  final reports = <_Json>[];
  final images = <List<int>>[];
  final problems = <String>[];
  final cleanup = <String>[];
  var passed = 0;
  for (final phase in phases) {
    final undo = <_Change>[];
    var tool = 'setup';
    McpAnswer? result;
    try {
      for (final change in phase.changes) {
        tool = change.tool;
        // The call may have taken effect even when the reply is missing.
        undo.add(change);
        final answer = await call(tool, change.setup);
        if (!_confirmed(tool, change.setup, answer)) {
          problems.add('$tool setup unconfirmed. ${answer.text}');
          break;
        }
      }
      if (problems.isEmpty) {
        tool = 'execute_action_chain';
        final answer = result = await call(tool, {
          'steps': phase.steps,
          if (phase.review) 'review': true,
        });
        final facts = answer.structured;
        if (answer.isError ||
            facts?['passed'] != true ||
            facts?['completedSteps'] != phase.steps.length ||
            (phase.review && facts?['review']?['incomplete'] != false)) {
          problems.add('Action or review failed. ${answer.text}');
        }
        if (answer.images.isNotEmpty) images.add(answer.images.first);
        if (problems.isEmpty && checkpoint != null) {
          tool = 'checkpoint';
          if (!await checkpoint(phase.name)) {
            problems.add(
              'Checkpoint incomplete. Inspect the current screen before continuing.',
            );
          }
        }
      }
    } catch (_) {
      problems.add('$tool did not return a confirmed result.');
    } finally {
      for (final change in undo.reversed) {
        var restored = false;
        try {
          restored = _confirmed(
            change.tool,
            change.undo,
            await call(change.tool, change.undo),
          );
        } catch (_) {
          // Keep restoring the other settings even if the server disconnected.
        }
        if (!restored) {
          cleanup.add('${change.tool} (${change.undo.keys.first})');
        }
      }
    }
    final ok = problems.isEmpty && cleanup.isEmpty;
    final facts = result?.structured;
    final failed = facts?['failedStep'];
    final kind = facts?['failureKind'];
    // No raw SDK error text in machine-readable diagnoses. Require the
    // counts and original step to corroborate an assertion before using it.
    final confirmed =
        !ok &&
        result?.isError == true &&
        facts?['passed'] == false &&
        facts?['status'] == null &&
        failed is int &&
        failed > 0 &&
        failed <= phase.steps.length &&
        phase.steps[failed - 1]['tool'] == 'assert_widget' &&
        facts?['totalSteps'] == phase.steps.length &&
        facts?['completedSteps'] == failed - 1;
    reports.add({
      'name': phase.name,
      'passed': ok,
      if (confirmed && assertionAdvice.containsKey(kind)) 'failureKind': kind,
      if (result?.structured?['failedStep'] case final int failedStep)
        'failedStep': failedStep,
      if (result?.structured?['status'] case final String status)
        'status': status,
      if (result?.structured?['review'] case final Map review) 'review': review,
    });
    if (!ok) break;
    passed++;
  }
  final failed = passed != phases.length;
  return McpAnswer(
    failed,
    [
      '$passed/${phases.length} phases passed.',
      if (failed) 'Stopped at ${reports.last['name']}.',
      if (cleanup.isNotEmpty)
        'Cleanup unconfirmed for ${cleanup.join(", ")}. Inspect the app before continuing.',
      ...problems,
    ].join(' '),
    images,
    {
      'passed': !failed,
      'completed': passed,
      'total': phases.length,
      'phases': reports,
      'cleanupFailures': cleanup,
    },
  );
}
