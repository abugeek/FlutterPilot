import 'dart:convert';

import 'action_chain.dart';

/// Expand a fixed form/check template once, before any app calls. Row values
/// are data, never tool names, selectors, source code or nested templates.
class ActionMatrix {
  ActionMatrix._(this.steps, this.columns, this.rows);
  final List<Map<String, String>> steps;
  final int columns;
  final int rows;

  static final _variable = RegExp(r'^\{\{([a-zA-Z][a-zA-Z0-9_]*)\}\}$');

  static ActionMatrix prepare(
    List template,
    List rows,
    ChainPreflight Function(List steps) validate,
  ) {
    if (template.isEmpty ||
        template.length > 12 ||
        rows.isEmpty ||
        rows.length > 100 ||
        template.length * rows.length > 512) {
      throw const FormatException(
        'Use 1–100 rows, 1–12 steps and at most 512 expanded steps.',
      );
    }
    final steps = <Map<String, String>>[];
    var bytes = 0;
    for (final (i, row) in rows.indexed) {
      if (row is! Map) throw FormatException('Row ${i + 1} must be an object.');
      final batch = <Map<String, dynamic>>[];
      final used = <String>{};
      for (final raw in template) {
        final step = chainStep(raw);
        if (step == null ||
            !const {'enter_text', 'assert_widget'}.contains(step.tool)) {
          throw const FormatException(
            'Row templates support enter_text and assert_widget.',
          );
        }
        final args = Map.of(step.arguments);
        final allowed = step.tool == 'enter_text'
            ? const {'text', 'key'}
            : const {'key', 'text', 'exact', 'visibility'};
        final key = args['key'];
        if (!args.keys.every(allowed.contains) ||
            key is! String ||
            key.trim().isEmpty ||
            key.contains('{{') ||
            args['text'] is! String) {
          throw const FormatException(
            'Use a fixed key and text for each step. Checks also accept exact and visibility.',
          );
        }
        final column = _variable.firstMatch(args['text'] as String)?.group(1);
        if (column != null) {
          final value = row[column];
          if (value is! String) {
            throw FormatException('Row ${i + 1} needs a string for "$column".');
          }
          used.add(column);
          args['text'] = value;
        }
        if (step.tool == 'assert_widget') args.putIfAbsent('exact', () => true);
        batch.add({'tool': step.tool, 'arguments': args});
      }
      if (used.isEmpty ||
          used.length != row.length ||
          batch.last['tool'] != 'assert_widget') {
        throw FormatException(
          'Use every column as {{column}} in text and end with assert_widget (row ${i + 1}).',
        );
      }
      final checked = validate(batch);
      if (!checked.ok) {
        throw FormatException('Row ${i + 1}: ${checked.problem}');
      }
      for (final step in checked.steps) {
        final native = inAppChainAction(step);
        if (native == null) {
          throw const FormatException('This step needs a server round trip.');
        }
        bytes += utf8.encode(jsonEncode(native)).length;
        if (bytes > 256 * 1024) {
          throw const FormatException('Expanded steps exceed 256 KiB.');
        }
        steps.add(native);
      }
    }
    return ActionMatrix._(steps, template.length, rows.length);
  }

  /// Keep cancellation boundaries between short batches of whole rows.
  Iterable<List<Map<String, String>>> get batches sync* {
    final size = (16 ~/ columns) * columns;
    for (var i = 0; i < steps.length; i += size) {
      yield steps.sublist(i, (i + size).clamp(0, steps.length));
    }
  }
}
