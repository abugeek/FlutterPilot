import 'package:mcp_dart/mcp_dart.dart';

import 'redaction.dart';
import 'retired_tools.dart';
import 'sdk_protocol.dart';
import 'test_writer.dart';

/// execute_action_chain: steps in the shape every tool that runs other tools
/// takes (run_on_devices, profile_action, a leak-check cycle).
typedef ChainStep = ({String tool, Map<String, dynamic> arguments});

/// The public schema of one composite step (task 02 §3): `tool` is required and
/// `arguments` is an object. Shared by every tool that runs other tools, so the
/// envelope reads the same everywhere and a nested call is coerced exactly as a
/// direct one (`_toolArgGates`) before [preflightChain] validates it.
///
/// Deliberately compact: the step tool's own argument constraints stay
/// authoritative in its registered schema, because copying every schema into
/// every composite would be an enormous union. Reject misplaced arguments
/// rather than silently dropping them.
JsonSchema compositeStepSchema() => JsonSchema.object(
  properties: {'tool': JsonSchema.string(), 'arguments': JsonSchema.object()},
  required: ['tool'],
);

/// Reads one canonical step, `{"tool": ..., "arguments": {...}}`; null for
/// anything else. A step is exactly a tool call, so there is no second shape
/// (task 02 §3): an old `{"action": ..., "target": ...}` entry reads as
/// nothing and is refused with the shape spelled out, never translated.
ChainStep? chainStep(Object? raw) {
  if (raw is! Map || raw.keys.any((k) => k != 'tool' && k != 'arguments')) {
    return null;
  }
  final tool = raw['tool'];
  if (tool is! String) return null;
  final arguments = raw['arguments'];
  if (arguments != null && arguments is! Map) return null;
  return (
    tool: tool,
    arguments: Map<String, dynamic>.from(arguments as Map? ?? const {}),
  );
}

/// [step] as an action of the SDK's own chain, which runs inside the app
/// without a round trip per step: tap, text entry, key presses, simple
/// navigation, toggling, scrolling, assertions, waits, or clearing fields.
Map<String, String>? inAppChainAction(ChainStep step) {
  final arguments = step.arguments;
  final field = widgetTarget(arguments);
  final target = field ?? arguments['text']?.toString();
  final exact = arguments['exact'] == true;
  final timeout = arguments['timeoutMs']?.toString() ?? '3000';
  final hasWaitOpts =
      arguments['waitFor'] != null ||
      arguments['failureKey'] != null ||
      arguments['anyOf'] != null;

  switch (step.tool) {
    case 'tap_widget':
      if (arguments['ref'] != null) return null;
      if (target == null || target.isEmpty) return null;
      if (hasWaitOpts) return null;
      final gesture = arguments['gesture']?.toString();
      if (gesture == null || gesture == 'tap') {
        return {'action': 'tap', 'target': target};
      }
      if (gesture == 'double' || gesture == 'double_tap') {
        return {'action': 'double_tap', 'target': target};
      }
      if (gesture == 'long' || gesture == 'long_press') {
        return {
          'action': 'long_press',
          'target': target,
          if (arguments['durationMs'] != null)
            'durationMs': '${arguments['durationMs']}',
        };
      }
      return null;
    case 'gesture_widget':
      if (hasWaitOpts) return null;
      final gesture = arguments['gesture']?.toString();
      if (target == null || target.isEmpty) return null;
      if (gesture == 'swipe') {
        final direction = arguments['direction']?.toString() ?? 'up';
        if (direction != 'up' &&
            direction != 'down' &&
            direction != 'left' &&
            direction != 'right') {
          return null;
        }
        return {
          'action': 'swipe',
          'target': target,
          'direction': direction,
          if (arguments['distance'] != null)
            'distance': '${arguments['distance']}',
        };
      }
      if (gesture == 'double' || gesture == 'double_tap') {
        return {'action': 'double_tap', 'target': target};
      }
      if (gesture == 'long' || gesture == 'long_press') {
        return {
          'action': 'long_press',
          'target': target,
          if (arguments['durationMs'] != null)
            'durationMs': '${arguments['durationMs']}',
        };
      }
      return null;
    case 'enter_text':
      if (hasWaitOpts ||
          arguments['mark'] != null ||
          arguments['submit'] == true) {
        return null;
      }
      final text = arguments['text'];
      if (text is! String) return null;
      final fieldTarget = field ?? 'focused';
      return {'action': 'enter_text', 'target': fieldTarget, 'text': text};
    case 'press_key':
      if (hasWaitOpts || arguments['modifiers'] != null) return null;
      final key = arguments['key']?.toString();
      if (key == null || key.isEmpty) return null;
      // System Back and repeated presses need the same handler as standalone calls.
      if (key.toLowerCase() == 'back' || arguments['count'] != null) {
        return null;
      }
      return {'action': 'press_key', 'target': key};
    case 'navigate_to':
      if (hasWaitOpts ||
          arguments['action'] != null ||
          arguments['deepLink'] == true ||
          arguments['pathParams'] != null ||
          arguments['queryParams'] != null) {
        return null;
      }
      final route = arguments['route']?.toString();
      if (route == null || route.isEmpty) return null;
      return {'action': 'navigate_to', 'target': route};
    case 'scroll_into_view':
      if (hasWaitOpts ||
          arguments['tap'] == true ||
          arguments['fraction'] != null ||
          target == null ||
          target.isEmpty) {
        return null;
      }
      return {'action': 'scroll_into_view', 'target': target};
    case 'assert_widget':
      if (target == null || target.isEmpty) return null;
      if (arguments['enabled'] != null ||
          arguments['count'] != null ||
          arguments['visible'] != null) {
        return null;
      }
      return {
        'action': 'assert_widget',
        'target': target,
        if (arguments['text'] != null && field != null)
          'text': arguments['text'].toString()
        else if (arguments['text'] != null)
          'matchText': 'true',
        'visibility': ?arguments['visibility']?.toString(),
        if (exact) 'exact': 'true',
      };
    case 'wait_for':
      if (arguments['animations'] != null ||
          arguments['frames'] != null ||
          arguments['state'] != null ||
          arguments['failureKey'] != null ||
          arguments['anyOf'] != null ||
          arguments['gone'] == true) {
        return null;
      }
      final route = arguments['route']?.toString();
      if (route != null && route.isNotEmpty) {
        if (target != null && target.isNotEmpty) return null;
        return {
          'action': 'wait_for_route',
          'target': route,
          'timeoutMs': arguments['timeoutMs']?.toString() ?? '5000',
        };
      }
      if (target == null || target.isEmpty) return null;
      return {
        'action': 'wait_for',
        'target': target,
        'timeoutMs': timeout,
        'visibility': ?arguments['visibility']?.toString(),
      };
    case 'toggle_checkbox':
      if (hasWaitOpts) return null;
      final toggleTarget = field;
      if (toggleTarget == null || toggleTarget.isEmpty) return null;
      return {
        'action': 'toggle_checkbox',
        'target': toggleTarget,
        if (arguments.containsKey('value') && arguments['value'] is bool)
          'value': '${arguments['value']}',
      };
    case 'clear_text':
      if (target == null || target.isEmpty) return null;
      return {'action': 'clear_text', 'target': target};
    default:
      return null;
  }
}

/// What a chain run one tool at a time did: each step's first line, and in
/// full the last one — the screen it left, or why it failed. [outcomes] has
/// one response per step that ran.
String describeChain(
  List<String> tools,
  List<String> outcomes, {
  required bool failed,
}) {
  final ran = outcomes.length;
  final done = failed ? ran - 1 : ran;
  final buffer = StringBuffer(
    failed
        ? 'Action chain stopped after $done/${tools.length} steps.'
        : 'Action chain: $done/${tools.length} steps done.',
  );
  for (var i = 0; i < ran; i++) {
    final last = i == ran - 1;
    final text = last
        ? outcomes[i].trim()
        : outcomes[i].trim().split('\n').first;
    buffer.write(
      '\nStep ${i + 1} ${tools[i]}${last && failed ? ' failed' : ''}: $text',
    );
  }
  // Only after a failure: the steps behind it never ran.
  if (ran < tools.length) {
    buffer.write('\nNot run: ${tools.sublist(ran).join(', ')}.');
  }
  return buffer.toString();
}

/// A composite's steps, validated before any of them run.
class ChainPreflight {
  const ChainPreflight.ready(this.steps) : problem = null, problemStep = null;
  const ChainPreflight.invalid(this.problem, this.problemStep)
    : steps = const [];

  /// Canonical steps: retired names translated and each step's arguments
  /// brought to its tool's schema types. Empty when [problem] is not null.
  final List<ChainStep> steps;

  /// A refusal that names the offending path (`steps[2].arguments`), or null
  /// when [steps] may run.
  final String? problem;

  /// The 1-based index of the offending step, when [problem] is not null.
  final int? problemStep;

  bool get ok => problem == null;
}

/// The tool names a composite can run, sorted, for a refusal's "Tools:" line.
String listedTools(
  Set<String> allowedTools,
  bool Function(String tool) isAvailable,
) => (allowedTools.where(isAvailable).toList()..sort()).join(', ');

/// Validates one nested call the way the server validates a direct call:
/// retired-name translation, the composite's allowed tool family,
/// availability, the active profile / capability, and the tool's own argument
/// gate (its registered schema). Returns the canonical step, or a refusal that
/// names [path] — never both.
///
/// Shared by [preflightChain] and a single-target composite (profile_action),
/// so every nested path validates identically. [what] names the composite
/// ("run in a chain", "be profiled").
({ChainStep? step, String? problem}) preflightStep(
  String tool,
  Map<String, dynamic> arguments, {
  required Set<String> allowedTools,
  required bool Function(String tool) isAvailable,
  required String? Function(String tool) profileRefusal,
  required ({Map<String, dynamic> args, String? problem}) Function(
    String tool,
    Map<String, dynamic> args,
  )
  gate,
  required String path,
  String what = "run in a chain",
}) {
  final translated = translateRetiredStep(tool, arguments);
  if (!allowedTools.contains(translated.tool) ||
      !isAvailable(translated.tool)) {
    final listed = listedTools(allowedTools, isAvailable);
    return (
      step: null,
      problem: '$path: "${translated.tool}" can\'t $what. Tools: $listed.',
    );
  }
  final refusal = profileRefusal(translated.tool);
  if (refusal != null) return (step: null, problem: '$path: $refusal');
  final (args: coerced, problem: problem) = gate(
    translated.tool,
    translated.arguments,
  );
  if (problem != null) {
    return (step: null, problem: '$path.arguments: $problem');
  }
  if (coerced['screenshot'] == true) {
    return (
      step: null,
      problem: '$path: screenshot belongs on the top-level tool, not a step.',
    );
  }
  return (step: (tool: translated.tool, arguments: coerced), problem: null);
}

/// Validates every step of a composite before any of them runs: shape,
/// retired-step translation, the allowed tool family, availability, profile /
/// capability, and the step's own arguments (its nested contract). A malformed
/// step N means **zero** executed steps on every device — never "steps 1..N-1
/// ran, then a refusal".
///
/// [gate] is the per-tool argument check the server already applies to a
/// direct call (`_toolArgGates`), so a nested call and a direct call validate
/// identically. The returned steps carry the coerced arguments, so the caller
/// (and the in-app fast path) acts on canonical input only. [field] names the
/// argument in a refusal (`steps[2]` or `cycle[2]`).
ChainPreflight preflightChain(
  Object? rawSteps, {
  required Set<String> allowedTools,
  required bool Function(String tool) isAvailable,
  required String? Function(String tool) profileRefusal,
  required ({Map<String, dynamic> args, String? problem}) Function(
    String tool,
    Map<String, dynamic> args,
  )
  gate,
  String what = "run in a chain",
  String field = 'steps',
  String emptyProblem = 'steps is empty.',
}) {
  final raw = rawSteps is List ? rawSteps : const [];
  final steps = <ChainStep>[];
  for (var i = 0; i < raw.length; i++) {
    // Accept the short spelling on input only. No merging with arguments
    // or inferring that stray fields were meant as tool parameters.
    final item = raw[i];
    final shape = chainStep(
      item is Map && item.length == 2 && item['args'] is Map
          ? {'tool': item['tool'], 'arguments': item['args']}
          : item,
    );
    if (shape == null) {
      return ChainPreflight.invalid(
        '$field[$i]: not a {"tool": ..., "arguments": {...}} step. '
        'Put parameters inside arguments, e.g. '
        '{"tool":"tap_widget","arguments":{"key":"Save"}}.',
        i + 1,
      );
    }
    final result = preflightStep(
      shape.tool,
      shape.arguments,
      allowedTools: allowedTools,
      isAvailable: isAvailable,
      profileRefusal: profileRefusal,
      gate: gate,
      path: '$field[$i]',
      what: what,
    );
    if (result.problem != null) {
      return ChainPreflight.invalid(result.problem!, i + 1);
    }
    steps.add(result.step!);
  }
  if (steps.isEmpty) return ChainPreflight.invalid(emptyProblem, null);
  return ChainPreflight.ready(steps);
}

/// A ref, mark or typed character is not a stable, reviewable flow step.
/// The SDK must additionally approve every actual destination of enter_text.
bool recordableStep(ChainStep step) {
  final a = step.arguments;
  // A selector, assertion or route may carry the same credentials as
  // typed input. Masking it would silently change the recorded action.
  if (Redaction.text('$a') != '$a' ||
      a.containsKey('ref') ||
      a.containsKey('mark') ||
      RegExp(
        r'^(?:#|mark:?)\d+$',
        caseSensitive: false,
      ).hasMatch('${a['key']}')) {
    return false;
  }
  return switch (step.tool) {
    'enter_text' =>
      a['text'] is String && a.keys.every((k) => k == 'key' || k == 'text'),
    'press_key' =>
      a.length == 1 &&
          const {'enter', 'tab', 'escape', 'back'}.contains(a['key']),
    'fill_form' => false,
    _ => true,
  };
}

/// An action with waitFor as the two plain steps a saved flow can replay.
List<ChainStep> splitWait(ChainStep step) {
  final a = {...step.arguments};
  final target = a.remove('waitFor');
  if (step.tool == 'wait_for' ||
      target is! String ||
      a['failureKey'] != null ||
      a['anyOf'] != null) {
    return [step];
  }
  final timeout = a.remove('timeoutMs') ?? 5000; // waitFor's own default
  return [
    (tool: step.tool, arguments: a),
    (tool: 'wait_for', arguments: {'key': target, 'timeoutMs': timeout}),
  ];
}

/// Only export steps the test writer can express. A missing expectation
/// would let a generated regression test pass after the feature broke.
Map<String, dynamic>? chainRecordingStep(ChainStep step) {
  final a = step.arguments;
  final key = a['key'];
  final finder = key is String
      ? 'find.byKey(const Key(${dartString(key)}))'
      : null;
  if (step.tool == 'assert_widget') {
    if (a['visibility'] != null || a['asserts'] != null) return null;
    if (a['type'] != null && a['count'] != null) {
      return {
        'type': 'expectCount',
        'widgetType': a['type'],
        'count': a['count'],
      };
    }
    if (a['text'] != null) {
      if (a.keys.any((k) => k != 'text' && k != 'exact')) return null;
      return {
        'type': 'expectText',
        'text': a['text'],
        'exact': a['exact'] == true,
      };
    }
    if (finder == null) return null;
    return {
      'type': a['enabled'] == null ? 'expectVisible' : 'expectEnabled',
      'finder': finder,
      'enabled': ?a['enabled'],
    };
  }
  if (step.tool == 'press_key') {
    return key == 'back' ? {'type': 'back'} : {'type': 'pressKey', 'key': key};
  }
  if (finder == null) return null;
  if (step.tool == 'tap_widget' && a.length == 1) {
    return {'type': 'tap', 'finder': finder};
  }
  if (step.tool == 'enter_text') {
    return {'type': 'enterText', 'finder': finder, 'text': a['text']};
  }
  return null;
}
