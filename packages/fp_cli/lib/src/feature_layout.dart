part of 'feature_checks.dart';

// Predictions are separate from errors. A parent can tighten a SizedBox,
// a theme can constrain an input and actual line metrics depend on fonts.
const _hints = [
  'fixedOverflow',
  'narrowViewport',
  'unboundedInput',
  'tightText',
  'designSpec',
  'rowText',
];

void _addHint(List<Map<String, dynamic>> out, Map<String, dynamic> item) {
  final rank = _hints.indexOf(item['kind']);
  final at = out.indexWhere((v) => _hints.indexOf(v['kind']) > rank);
  if (at < 0 && out.length >= 5) return;
  out.insert(at < 0 ? out.length : at, item);
  if (out.length > 5) out.removeLast();
}

class _Layout {
  _Layout(this.widgets, this.spec, this.viewportWidth, [this.availableHeight]);
  final int? availableHeight;
  final int? viewportWidth;
  final _Widgets widgets;
  final Map<String, dynamic>? spec;

  static Expression? _unwrap(Expression? v) {
    while (v is ParenthesizedExpression) {
      v = v.expression;
    }
    return v;
  }

  static num? _literal(Expression? e) {
    final v = switch (_unwrap(e)) {
      IntegerLiteral(:final value) => value,
      DoubleLiteral(:final value) => value,
      _ => null,
    };
    return v != null && v.isFinite && v >= 0 && v <= 100000 ? v : null;
  }

  static String _show(num n) =>
      n == n.round() ? '${n.round()}' : n.toStringAsFixed(2);

  ArgumentList? _call(Expression? expression, String name) {
    final args = switch (_unwrap(expression)) {
      InstanceCreationExpression(:final argumentList) => argumentList,
      MethodInvocation(:final argumentList) => argumentList,
      _ => null,
    };
    return args != null && widgets._name(args) == name ? args : null;
  }

  static num? _number(ArgumentList args, String slot) =>
      _literal(_Widgets._arg(args, slot));
  static String? _ctor(ArgumentList a) => a.beginToken.previous?.lexeme;
  static List<num?> _sides(ArgumentList? args) {
    if (args == null) return const [];
    final positional = args.arguments
        .whereType<Expression>()
        .map(_literal)
        .toList();
    switch (_ctor(args)) {
      case 'all':
        if (positional.length == 1) return List.filled(4, positional.first);
      case 'fromLTRB':
        if (positional.length == 4) return positional;
      case 'symmetric':
      case 'only':
        final names = _ctor(args) == 'only'
            ? ['left', 'top', 'right', 'bottom']
            : ['horizontal', 'vertical', 'horizontal', 'vertical'];
        return [
          for (final k in names)
            _Widgets._arg(args, k) == null ? 0 : _number(args, k),
        ];
    }
    return const [];
  }

  num? _insets(ArgumentList args, String axis) {
    final padding = _Widgets._arg(args, 'padding');
    if (padding == null) return 0;
    final sides = _sides(_call(padding, 'EdgeInsets'));
    if (sides.length != 4) return null;
    final i = axis == 'width' ? 0 : 1;
    final a = sides[i], b = sides[i + 2];
    return a == null || b == null ? null : a + b;
  }

  num? _extent(ArgumentList args, String axis) {
    if (_ctor(args) == 'square') return _number(args, 'dimension');
    if (!const {'SizedBox', 'Container'}.contains(_ctor(args))) return null;
    if (_Widgets._arg(args, 'constraints') != null) return null;
    return _number(args, axis);
  }

  // Look outward only through literal child slots. Never use a grandparent
  // width across a flex, builder, scroll view or unknown render object.
  num? _budget(ArgumentList args, String axis) {
    num consumed = 0;
    for (var i = 0; i < 8; i++) {
      final parent = widgets._parent(args);
      if (parent == null || parent.slot != 'child') return null;
      args = parent.args;
      if (parent.name == 'Padding' || parent.name == 'Container') {
        final inset = _insets(args, axis);
        if (inset == null) return null;
        consumed += inset;
      }
      if (parent.name == 'Padding') continue;
      if (parent.name != 'SizedBox' && parent.name != 'Container') return null;
      final size = _extent(args, axis);
      if (size == null) return null;
      return (size - consumed).clamp(0, size);
    }
    return null;
  }

  // A plan width is only a test case. Stop at callbacks and widgets that
  // might legitimately give the row more room (including scroll views).
  bool _screenFlex(ArgumentList args) {
    for (var i = 0; i < 8; i++) {
      final parent = widgets._parent(args);
      if (parent == null) {
        final edge = args.parent?.parent;
        return edge is ReturnStatement || edge is ExpressionFunctionBody;
      }
      if (parent.name == 'Scaffold' && parent.slot == 'body') return true;
      if (!(parent.name == 'Column' && parent.slot == 'children' ||
          const {
                'Padding',
                'SafeArea',
                'Center',
                'Align',
              }.contains(parent.name) &&
              parent.slot == 'child'))
        return false;
      args = parent.args;
    }
    return false;
  }

  static _Risk _hint(ArgumentList a, String kind, String code, String fix) =>
      (kind: kind, code: code, fix: fix, offset: a.parent!.offset);

  // A current-screen audit cannot see conditional buttons or rows that
  // have not been built yet. These are review prompts, never verdicts.
  _Risk? actionHint(ArgumentList a, String name) {
    Expression? arg(String key) => _Widgets._arg(a, key);
    if (name == 'IconButton') {
      final parent = a.parent?.parent;
      if (parent is! IfElement && parent is! ConditionalExpression) return null;
      final icon = _call(arg('icon'), 'Icon');
      if (icon == null ||
          _Widgets._arg(icon, 'color') != null ||
          arg('color') != null ||
          arg('style') != null ||
          arg('onPressed') == null ||
          arg('onPressed') is NullLiteral)
        return null;
      return _hint(
        a,
        'iconContrast',
        'IconButton.conditional',
        'This conditional action inherits its icon color. Check it when visible. '
            'For an enabled action on a surface use the matching theme onSurface '
            'color for at least 3:1 contrast, preserving disabled styling.',
      );
    }
    if (name == 'Semantics' &&
        (arg('checked') != null || arg('toggled') != null) &&
        arg('label') == null &&
        arg('attributedLabel') == null &&
        (_call(arg('child'), 'GestureDetector') != null ||
            _call(arg('child'), 'InkWell') != null)) {
      return _hint(
        a,
        'toggleLabel',
        'Semantics.toggle',
        'When adding rows, give each toggle its own localized Semantics.label '
            'with item identity. Checked state and a sibling field do not name the action.',
      );
    }
    if (name != 'InkWell' && name != 'GestureDetector') return null;
    if (arg('onTap') == null || arg('onTap') is NullLiteral) return null;
    // Custom checklist rows often appear only after the first edit.
    // Count the icon and literal padding *inside* the handler. Never
    // treat this intrinsic estimate as a measured hit rectangle.
    final padding = _call(arg('child'), 'Padding');
    if (padding != null) {
      final child = _Widgets._arg(padding, 'child');
      final swap = _call(child, 'AnimatedSwitcher');
      final icon = _call(
        swap == null ? child : _Widgets._arg(swap, 'child'),
        'Icon',
      );
      if (icon == null || _Widgets._arg(icon, 'applyTextScaling') != null)
        return null;
      final size = _number(icon, 'size');
      final dx = _insets(padding, 'width'), dy = _insets(padding, 'height');
      if (size == null ||
          size == 0 ||
          dx == null ||
          dy == null ||
          (size + dx >= 48 && size + dy >= 48))
        return null;
      return _hint(
        a,
        'tapArea',
        'action.iconPadding',
        'Icon plus padding is ${_show(size + dx)}×${_show(size + dy)}dp. '
            'For every affected row action, give the handler a 48×48dp '
            'child with a centered icon. Keep room for the field.',
      );
    }
    final box = _call(arg('child'), 'SizedBox');
    if (box == null) return null;
    for (final axis in ['width', 'height']) {
      final size = _extent(box, axis);
      if (size == null || size <= 0 || size >= 48) continue;
      return _hint(
        a,
        'tapArea',
        'action.SizedBox',
        'Child $axis is ${_show(size)}dp. Check the actual tap area. '
            'Put padding inside the handler or constrain it to at least 48×48dp.',
      );
    }
    return null;
  }

  Iterable<_Risk> hints(ArgumentList a, String name) sync* {
    if (name == 'Row' || name == 'Column') {
      final children = _Widgets._arg(a, 'children');
      if (children is ListLiteral &&
          children.elements.length >= 2 &&
          children.elements.every((e) => e is Expression)) {
        final width = name == 'Row';
        final axis = width ? 'width' : 'height';
        final budget = _budget(a, axis);
        final viewport =
            budget == null &&
                (width ? viewportWidth : availableHeight) != null &&
                _screenFlex(a)
            ? (width ? viewportWidth : availableHeight)
            : null;
        final spacing = _number(a, 'spacing') ?? 0;
        num needed = spacing * (children.elements.length - 1);
        ArgumentList? label;
        for (final child in children.elements.cast<Expression>()) {
          if (width) label ??= _call(child, 'Text');
          if (budget == null && viewport == null) continue;
          final box = _call(child, 'SizedBox') ?? _call(child, 'Container');
          if (box != null) needed += _extent(box, axis) ?? 0;
        }
        if (budget != null && needed > budget + 0.001) {
          yield _hint(
            a,
            'fixedOverflow',
            '$name.$axis',
            'Fixed children and spacing need ${_show(needed)}dp in ${_show(budget)}dp of $axis (${_show(needed - budget)}dp over). Flex the content or allow wrapping and verify the actual constraints.',
          );
        } else if (viewport != null && needed > viewport + 0.001) {
          yield _hint(
            a,
            'narrowViewport',
            width ? 'Row.viewport' : 'Column.viewport',
            !width
                ? 'Fixed children and spacing need ${_show(needed)}dp above the keyboard in ${viewport}dp. Allow vertical scrolling and keep actions reachable.'
                : 'Fixed children and spacing need ${_show(needed)}dp at a requested ${viewport}dp viewport. Check whether this row appears there and adapt or wrap it.',
          );
        } else if (label != null && !_horizontalScroller(a)) {
          yield _hint(
            label,
            'rowText',
            'Row.Text',
            'Row measures this Text without a width limit. Check the longest translation at 2x. Use Flexible for wrapping if the row is bounded.',
          );
        }
      }
    } else if (name == 'TextField' || name == 'TextFormField') {
      final parent = widgets._parent(a);
      final decoration = _Widgets._arg(a, 'decoration');
      final input = _call(decoration, 'InputDecoration');
      if (parent?.name == 'Row' &&
          parent?.slot == 'children' &&
          (decoration == null ||
              input != null && _Widgets._arg(input, 'constraints') == null)) {
        yield _hint(
          a,
          'unboundedInput',
          'Row.$name',
          'A decorated $name in Row needs a width limit. Check the input theme, use Expanded in a bounded row or give the field a finite width.',
        );
      }
    } else if (name == 'Text') {
      final style = _call(_Widgets._arg(a, 'style'), 'TextStyle');
      if (style != null) {
        final size = _number(style, 'fontSize'),
            height = _number(style, 'height');
        if (size != null &&
            size > 0 &&
            height != null &&
            height > 0 &&
            _Widgets._arg(a, 'textScaler') == null &&
            _Widgets._arg(a, 'textScaleFactor') == null &&
            _Widgets._arg(a, 'strutStyle') == null &&
            _Widgets._arg(a, 'textHeightBehavior') == null) {
          final budget = _budget(a, 'height');
          if (budget != null && size * height * 2 > budget + 0.001) {
            final scale = size * height > budget + 0.001 ? 1 : 2;
            yield _hint(
              a,
              'tightText',
              'Text.height',
              'One line at ${scale}x is about ${_show(size * height * scale)}dp in ${_show(budget)}dp of height. Let the box grow and check large text on device.',
            );
          }
        }
        if (spec != null) yield* _tokens(style, 'TextStyle');
      }
    }
    if (spec != null &&
        const {
          'Row',
          'Column',
          'Wrap',
          'Container',
          'Padding',
          'Card',
          'SizedBox',
          'ClipRRect',
          'Icon',
          'DecoratedBox',
        }.contains(name)) {
      yield* _tokens(a, name);
    }
  }

  bool _horizontalScroller(ArgumentList a) {
    final p = widgets._parent(a);
    return p != null &&
        (p.name == 'FittedBox' ||
            const {'SingleChildScrollView', 'ListView'}.contains(p.name) &&
                _Widgets._arg(p.args, 'scrollDirection')?.toSource() ==
                    'Axis.horizontal');
  }

  Iterable<_Risk> _tokens(ArgumentList a, String name) sync* {
    _Risk? token(String key, String token, num? value) {
      final choices = spec?[key];
      if (choices is! List ||
          value == null ||
          value <= 0 ||
          choices.contains(value))
        return null;
      num? near;
      for (final v in choices.whereType<num>()) {
        if (near == null || (v - value).abs() < (near - value).abs()) near = v;
      }
      if (near == null) return null;
      return _hint(
        a,
        'designSpec',
        '$name.$token',
        '$name.$token ${_show(value)} is outside designSpec.$key. Nearest approved value is ${_show(near)}. Check the component role.',
      );
    }

    if (name == 'TextStyle') {
      final mismatch = token('fontSizes', 'fontSize', _number(a, 'fontSize'));
      if (mismatch != null) yield mismatch;
    }
    if (spec?['spacing'] != null) {
      for (final key in ['spacing', 'runSpacing']) {
        final mismatch = token('spacing', key, _number(a, key));
        if (mismatch != null) yield mismatch;
      }
      for (final key in ['padding', 'margin']) {
        final insets = _call(_Widgets._arg(a, key), 'EdgeInsets');
        for (final n in _sides(insets).toSet()) {
          final mismatch = token('spacing', key, n);
          if (mismatch != null) yield mismatch;
        }
      }
      if (name == 'SizedBox' &&
          _ctor(a) == 'SizedBox' &&
          _Widgets._arg(a, 'child') == null) {
        final parent = widgets._parent(a);
        if (parent != null &&
            const {'Row', 'Column'}.contains(parent.name) &&
            parent.slot == 'children') {
          final horizontal = parent.name == 'Row';
          if (_Widgets._arg(a, horizontal ? 'height' : 'width') == null) {
            final mismatch = token(
              'spacing',
              'gap',
              _number(a, horizontal ? 'width' : 'height'),
            );
            if (mismatch != null) yield mismatch;
          }
        }
      }
    }
    if (name == 'Container' || name == 'DecoratedBox') {
      final decoration = _call(_Widgets._arg(a, 'decoration'), 'BoxDecoration');
      if (decoration != null) yield* _tokens(decoration, 'BoxDecoration');
    }
    if (name == 'Card') {
      final shape = _call(_Widgets._arg(a, 'shape'), 'RoundedRectangleBorder');
      if (shape != null) yield* _tokens(shape, 'RoundedRectangleBorder');
    }
    if (spec?['radii'] != null) {
      final radius = _call(_Widgets._arg(a, 'borderRadius'), 'BorderRadius');
      if (radius != null &&
          _ctor(radius) == 'circular' &&
          radius.arguments.length == 1) {
        final mismatch = token(
          'radii',
          'borderRadius',
          _literal(radius.arguments.whereType<Expression>().firstOrNull),
        );
        if (mismatch != null) yield mismatch;
      }
    }
    final colors = spec?['colors'];
    if (colors is List) {
      final color = _call(_Widgets._arg(a, 'color'), 'Color');
      if (color != null &&
          _ctor(color) == 'Color' &&
          color.arguments.length == 1) {
        final literal = color.arguments.first;
        if (literal case IntegerLiteral(value: final int argb)) {
          if (argb >= 0x01000000 && argb <= 0xffffffff) {
            final hex =
                '#${argb.toRadixString(16).padLeft(8, '0').toUpperCase()}';
            if (!colors.whereType<String>().any(
              (v) =>
                  (v.length == 7 ? '#FF${v.substring(1)}' : v).toUpperCase() ==
                  hex,
            )) {
              yield _hint(
                a,
                'designSpec',
                '$name.color',
                '$name.color $hex is outside designSpec.colors. Use the approved theme role for this state.',
              );
            }
          }
        }
      }
    }
  }
}
