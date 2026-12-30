import 'dart:io';

import 'action_chain.dart';
import 'dart_bodies.dart';
import 'redaction.dart';

/// Keep only replayable tool inputs in memory. Never mine app output, logs,
/// screenshots or unapproved field values for expectations.
class TaskFlow {
  final _steps = <ChainStep>[];
  int _before = 0;
  bool _restart = false;
  String? problem;

  void drop(String reason) {
    _steps.clear();
    problem ??= '$reason Start over with hot_reload(restart: true).';
  }

  void reload({required bool restart}) {
    if (restart && (problem != null || _before != 0)) {
      _steps.clear();
      _before = 0;
      problem = null;
    }
    if (problem != null || _before != 0) return;
    if (_steps.isNotEmpty && _steps.last.tool == 'assert_widget') {
      _before = _steps.length;
      _restart = restart;
    } else if (restart) {
      _steps.clear();
    }
  }

  void add(List<ChainStep> raw, {required bool approved}) {
    if (problem != null) return;
    final steps = [for (final step in raw) ...splitWait(step)];
    if (_steps.length + steps.length > 80) {
      return drop('More than 80 steps.');
    }
    for (final step in steps) {
      if (!safe(step) || (step.tool == 'enter_text' && !approved)) {
        return drop(
          'Cannot record ${step.tool}. Use simple chains with synthetic data.',
        );
      }
    }
    _steps.addAll(steps);
  }

  /// What ran before a check found something else on screen. The check only
  /// looked, so the app is where these steps left it. Null for any other
  /// failure, which may have stopped halfway through an action.
  static List<ChainStep>? beforeFailedCheck(
    String tool,
    List<ChainStep>? steps,
    Map<String, dynamic>? verdict,
  ) {
    const checks = {'assert_widget', 'wait_for'};
    if (checks.contains(tool)) return const [];
    final failed = verdict?['failedStep'];
    if (tool != 'execute_action_chain' ||
        steps == null ||
        failed is! int ||
        failed < 1 ||
        failed > steps.length ||
        verdict?['completedSteps'] != failed - 1 ||
        !checks.contains(steps[failed - 1].tool)) {
      return null;
    }
    return steps.sublist(0, failed - 1);
  }

  /// A reload keeps state, so include the entire setup, checks and all.
  /// A restart starts the second journey from scratch.
  Map<String, List<ChainStep>> plans(String name, List<ChainStep> last) {
    if (problem != null) throw FormatException(problem!);
    final all = [..._steps, ...last];
    if (all.length <= _before || all.last.tool != 'assert_widget') {
      throw const FormatException('End the new behavior with assert_widget.');
    }
    return {
      if (_before > 0) '$name-before': all.sublist(0, _before),
      name: _restart ? all.sublist(_before) : all,
    };
  }

  static bool safe(ChainStep step) =>
      recordableStep(step) &&
      inAppChainAction(step) != null &&
      step.arguments.values.every(
        (v) => v is num || v is bool || v is String && publicLabel(v),
      ) &&
      (step.tool != 'enter_text' ||
          synthetic.hasMatch(step.arguments['text'] as String));

  // Free-form input can be a person's name even when the field is public.
  static final synthetic = RegExp(
    r'^(?:\d{1,3}|(?:test|demo|sample)(?:[ _-]?\d{1,3})?)?$',
    caseSensitive: false,
  );
  static final _private = RegExp(
    r'[@?%\x00-\x1f]|(?:\d[ .()+-]*){5}|[a-z0-9_-]{32}|'
    r'\b(pin|otp|cvv|cvc|bearer|phone|email|address|ssn)\b',
    caseSensitive: false,
  );
  static bool publicLabel(String text) =>
      text.length <= 96 &&
      !Redaction.isSecret(text) &&
      Redaction.text(text) == text &&
      !_private.hasMatch(text);
}

/// Only save app copy (including small synthetic counts), never arbitrary
/// labels from the live account. Deliberately miss translations outside lib.
class TaskCopy {
  TaskCopy(this.lib);
  final Directory lib;
  late final _labels = <String>{
    for (final file
        in lib.listSync(recursive: true, followLinks: false).whereType<File>())
      if (file.path.endsWith('.dart')) ...dartStrings(file.readAsStringSync()),
  };

  // Flutter's own tooltips and dialog buttons (English defaults).
  static const _framework = {
    'Back',
    'Cancel',
    'Clear text',
    'Close',
    'Delete',
    'Dismiss',
    'More',
    'Next month',
    'Next page',
    'OK',
    'Open navigation menu',
    'Previous month',
    'Previous page',
    'Search',
    'Show menu',
  };
  static final _timeOrPrice = RegExp(r'^[$€£]?\d{1,2}[:.]\d{2}$');
  static final _count = RegExp(r'\b\d{1,3}\b');
  static final _selector = RegExp(r"^\w+\['([^']+)'\]$");

  bool permits(String value) {
    if (!TaskFlow.publicLabel(value)) return false;
    final label = _selector.firstMatch(value)?[1] ?? value;
    return TaskFlow.synthetic.hasMatch(label) ||
        _framework.contains(label) ||
        _timeOrPrice.hasMatch(label) ||
        _labels.contains(label) ||
        _labels.contains(label.replaceAll(_count, '#')) ||
        _composed(label);
  }

  static final _word = RegExp(r'\p{L}{2}', unicode: true);
  static final _rest = RegExp(
    r'^(?:\d{1,3}\p{Ll}?(?![\p{L}\d])|[^\p{L}\d])*$',
    unicode: true,
  );
  late final _parts = {
    for (final label in _labels)
      for (final part in label.split('#'))
        if (_word.hasMatch(part)) part.trim(),
  }.toList()..sort((a, b) => b.length.compareTo(a.length));

  /// `'$day · $time'` shows "Saturday · 12:10", which is in no literal. Allow
  /// a label made only of whole pieces of app copy and small numbers.
  bool _composed(String label) {
    var rest = label;
    for (final part in _parts) {
      if (!rest.contains(part)) continue;
      rest = rest.replaceAll(
        RegExp(
          '(?<![\\p{L}\\d])${RegExp.escape(part)}s?(?![\\p{L}\\d])',
          unicode: true,
        ),
        ' ',
      );
    }
    return rest != label && _rest.hasMatch(rest);
  }

  /// The first label of [step] that may be from the account, not the app.
  String? refused(ChainStep step) {
    for (final k in _labelled) {
      final value = step.arguments[k];
      if (value is String && !permits(value)) return value;
    }
    return null;
  }

  static const _labelled = [
    'key',
    'target',
    'selector',
    'identifier',
    'text',
    'route',
  ];

  bool allows(ChainStep step) =>
      step.tool == 'press_key' ||
      _labelled.every((k) {
        final value = step.arguments[k];
        return value == null || value is String && permits(value);
      });
}
