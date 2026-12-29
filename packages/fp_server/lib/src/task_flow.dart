import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'action_chain.dart';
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

  void add(List<ChainStep> steps, {required bool approved}) {
    if (problem != null) return;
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
  late final _labels = _readLabels();

  Set<String> _readLabels() {
    final copy = _CopyVisitor();
    for (final file
        in lib
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final parsed = parseString(
        content: file.readAsStringSync(),
        throwIfDiagnostics: false,
      );
      if (parsed.errors.isEmpty) parsed.unit.accept(copy);
    }
    return copy.labels;
  }

  static final _count = RegExp(r'\b\d{1,3}\b');
  static final _selector = RegExp(r"^\w+\['([^']+)'\]$");

  bool permits(String value) {
    if (!TaskFlow.publicLabel(value)) return false;
    final label = _selector.firstMatch(value)?[1] ?? value;
    return TaskFlow.synthetic.hasMatch(label) ||
        _labels.contains(label) ||
        _labels.contains(label.replaceAll(_count, '#'));
  }

  bool allows(ChainStep step) =>
      step.tool == 'press_key' ||
      ['key', 'target', 'selector', 'identifier', 'text', 'route'].every((k) {
        final value = step.arguments[k];
        return value == null || value is String && permits(value);
      });
}

/// A quoted example in a comment is not a label. Let Dart distinguish
/// literal strings from comments, escapes and interpolation expressions.
class _CopyVisitor extends RecursiveAstVisitor<void> {
  final labels = <String>{};

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    labels.add(node.value);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    labels.add(
      node.elements.map((e) => e is InterpolationString ? e.value : '#').join(),
    );
  }
}
