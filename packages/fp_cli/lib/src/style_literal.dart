part of 'feature_checks.dart';

// Restore one literal already present in the original app. Runtime strings
// identify the regression, but never supply Dart code for the replacement.
typedef _LiteralSite = ({AstNode widget, Expression value});

String? restoreStyleLiteral(
  String original,
  String current, {
  required int line,
  required int column,
  required String property,
  required String actual,
  required String expected,
  FeatureSet? features,
}) {
  if (actual == expected || line < 1 || column < 1) return null;
  List<_LiteralSite> sites(String source, String measurement) {
    final parsed = parseString(
      content: source,
      featureSet: features,
      throwIfDiagnostics: false,
    );
    if (parsed.errors.isNotEmpty) return [];
    final widgets = _flutterWidgets(parsed.unit);
    if (widgets == null) return [];
    final layout = _Layout(widgets, null, null);
    bool at(int offset) {
      final pos = parsed.lineInfo.getLocation(offset);
      return pos.lineNumber == line && pos.columnNumber == column;
    }

    final stack = <AstNode>[parsed.unit];
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      if (node is ArgumentList &&
          (at(node.parent!.offset) || at(node.beginToken.previous!.offset))) {
        final name = widgets._name(node);
        if (name == null || _Layout._ctor(node) != name) return [];
        return [
          for (final value in layout._styleLiterals(
            node,
            name,
            property,
            measurement,
          ))
            (widget: node.parent!, value: value),
        ];
      }
      stack.addAll(node.childEntities.whereType<AstNode>());
    }
    return [];
  }

  if (property == 'type') {
    final parts = actual.split('/'), prior = expected.split('/');
    if (parts.length != 2 ||
        prior.length != 2 ||
        (parts.first != prior.first && parts.last != prior.last))
      return null;
  }
  final before = sites(original, expected);
  if (before.isEmpty) return null;
  final after = sites(current, actual);
  String? result;
  for (final old in before) {
    final target = original.substring(old.widget.offset, old.widget.end);
    final token = original.substring(old.value.offset, old.value.end);
    for (final now in after) {
      final candidate = current.replaceRange(
        now.value.offset,
        now.value.end,
        token,
      );
      if (property == 'type' &&
          (now.value is SimpleIdentifier) !=
              (actual.split('/').last != expected.split('/').last))
        continue;
      if (candidate == current ||
          !candidate.startsWith(target, now.widget.offset) ||
          target.length != now.widget.length - now.value.length + token.length)
        continue;
      if (result != null) return null;
      result = candidate;
    }
  }
  return result;
}

extension _StyleLiterals on _Layout {
  // Only direct literals at the reported slot. Ignore aliases, arithmetic,
  // callbacks and inherited values even when they evaluate to the right number.
  Iterable<Expression> _styleLiterals(
    ArgumentList args,
    String name,
    String property,
    String measured,
  ) sync* {
    Expression? arg(ArgumentList? a, String key) =>
        a == null ? null : _Widgets._arg(a, key);
    bool numeric(Expression? e) => e is IntegerLiteral || e is DoubleLiteral;
    bool equals(Expression? e, String number) =>
        numeric(e) &&
        _Layout._literal(e) != null &&
        _Layout._literal(e) == num.tryParse(number);
    if (property == 'type' && name == 'Text') {
      final text = _call(arg(args, 'style'), 'TextStyle');
      final m = RegExp(r'^(\d+(?:\.\d+)?)sp/([1-9]00)$').firstMatch(measured);
      if (text == null || m == null || _Layout._ctor(text) != 'TextStyle')
        return;
      final size = arg(text, 'fontSize');
      if (equals(size, m[1]!)) yield size!;
      final weight = arg(text, 'fontWeight');
      if (weight is PrefixedIdentifier &&
          weight.prefix.name == 'FontWeight' &&
          weight.identifier.name == 'w${m[2]}')
        yield weight.identifier;
      return;
    }
    if (property == 'padding' || property == 'margin') {
      if (!const {'Container', 'Padding', 'Card'}.contains(name)) return;
      final padding = _call(arg(args, property), 'EdgeInsets');
      if (padding == null) return;
      final sides = _Layout._sides(padding);
      if (sides.length != 4 ||
          sides.contains(null) ||
          !measured.startsWith('[') ||
          !measured.endsWith(']'))
        return;
      final values = measured.substring(1, measured.length - 1).split(',');
      if (values.length != 4 ||
          [0, 1, 2, 3].any((i) => num.tryParse(values[i]) != sides[i]))
        return;
      for (final field in padding.arguments) {
        final v = field is NamedArgument ? field.argumentExpression : field;
        if (v is! Expression || !numeric(v)) return;
        yield v;
      }
      return;
    }
    if (!measured.endsWith('dp')) return;
    Expression? value;
    if (property == 'gap' && name == 'SizedBox' && arg(args, 'child') == null) {
      final width = arg(args, 'width'), height = arg(args, 'height');
      if (width != null && height != null) return;
      value = width ?? height;
    } else if (property == 'spacing' &&
            const {'Row', 'Column', 'Wrap'}.contains(name) ||
        property == 'runSpacing' && name == 'Wrap') {
      value = arg(args, property);
    } else if (property == 'radius') {
      final host = switch (name) {
        'Container' ||
        'DecoratedBox' => _call(arg(args, 'decoration'), 'BoxDecoration'),
        'Card' => _call(arg(args, 'shape'), 'RoundedRectangleBorder'),
        'ClipRRect' => args,
        _ => null,
      };
      final radius = _call(arg(host, 'borderRadius'), 'BorderRadius');
      if (radius == null ||
          _Layout._ctor(radius) != 'circular' ||
          radius.arguments.length != 1)
        return;
      value = radius.arguments.whereType<Expression>().firstOrNull;
    }
    if (equals(value, measured.substring(0, measured.length - 2))) yield value!;
  }
}
