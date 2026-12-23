part of 'composition_auditor.dart';

// These are opt-in design contracts for specific roles, never a score for
// arbitrary screens. Keep each measurement compact enough for feature runs.
bool _fullyVisible(Element element, Rect bounds) {
  final visible = HitTestUtils.visibleBounds(element);
  return visible != null &&
      visible.width >= bounds.width - 0.5 &&
      visible.height >= bounds.height - 0.5;
}

// Third-party Material implementations can define their own TextField
// classes. Require an actual editor under those controls. Don't treat an
// arbitrary keyed layout ancestor as a field or use its bounds.
bool _field(Element element) {
  final w = element.widget;
  if (w is TextField || w is TextFormField) return true;
  if (!const {'TextFormField', 'TextField'}.contains(baseTypeNameOf(w))) {
    return false;
  }
  var visited = 0;
  var editors = 0;
  void visit(Element child) {
    if (++visited > 256 || editors > 1) return;
    if (child.widget is EditableText) {
      editors++;
      return;
    }
    child.visitOnstageChildren(visit);
  }

  element.visitOnstageChildren(visit);
  return visited <= 256 && editors == 1;
}

_Json _fieldPair(Element first, Rect a, Element second, Rect b, bool rtl) {
  if (!_field(first) || !_field(second)) {
    return {
      'reason':
          'Put the keys directly on two TextField or TextFormField widgets.',
    };
  }

  // Infer flow from the rendered boxes, not the device or a breakpoint.
  // Fields sharing a row can differ in height due to help or errors.
  final stacked = b.top >= a.bottom - 0.5;
  final gap = stacked
      ? b.top - a.bottom
      : (rtl ? a.left - b.right : b.left - a.right);
  final offset = stacked
      ? (rtl ? b.right - a.right : b.left - a.left)
      : b.top - a.top;
  final visible = _fullyVisible(first, a) && _fullyVisible(second, b);
  final balanced =
      (a.width - b.width).abs() <= 2 &&
      a.width >= 143.5 &&
      b.width >= 143.5 &&
      a.width <= 560.5 &&
      b.width <= 560.5;
  return {
    'passed':
        visible && balanced && gap >= 7.5 && gap <= 32.5 && offset.abs() <= 2,
    'actual':
        '${stacked ? "stack" : "row"} widths ${_dp(a.width)}/${_dp(b.width)}, '
        'gap ${_dp(gap)}, ${stacked ? "start" : "top"} offset ${_dp(offset)}dp${visible ? "" : ", clipped"}',
    'expected':
        'Visible equal fields 144–560dp, 8–32dp gap in reading order. Align ${stacked ? "starts" : "tops"} and widths within 2dp.',
  };
}

// Independent Material libraries expose the same callback on distinct
// Dart types. Read the public property only, never invoke the callback.
bool? _otherButton(Widget widget) {
  final type = baseTypeNameOf(widget);
  if (!type.endsWith('Button') && !type.endsWith('ButtonWithIcon')) {
    return null;
  }
  try {
    final Object? pressed = (widget as dynamic).onPressed;
    if (pressed == null) return false;
    return pressed is VoidCallback ? true : null;
  } on Object {
    return null;
  }
}

_Json _primaryAction(
  Element element,
  Rect bounds, {
  bool fullyClipped = false,
}) {
  // A hit alone could be a decorative box or a disabled material control.
  final enabled = switch (element.widget) {
    ButtonStyleButton w => w.onPressed != null,
    FloatingActionButton w => w.onPressed != null,
    IconButton w => w.onPressed != null,
    _ => _otherButton(element.widget),
  };
  if (enabled == null) {
    return {
      'reason':
          'Put the key on a Material button, IconButton or FloatingActionButton.',
    };
  }
  if (fullyClipped) {
    final view = HitTestUtils.viewOfRenderObject(element.renderObject);
    final top = SoftKeyboard.top(view);
    return {
      'passed': false,
      'actual':
          'fully clipped, center blocked, full ${_dp(bounds.width)}×${_dp(bounds.height)}dp at y=${_dp(bounds.top)}'
          '${top == null ? "" : ", keyboard y=${_dp(top)}"}',
      'expected':
          'Keep at least 48×48dp of the primary action reachable. Pin it outside scrolling content or reduce nonessential decoration.',
    };
  }
  final target = HitTestUtils.visibleBounds(element);
  if (target == null) return {'reason': 'The button is no longer visible.'};
  final reachable = enabled && HitTestUtils.isElementHittable(element);
  final clipped =
      target.height + 0.5 < bounds.height || target.width + 0.5 < bounds.width;
  var context = '';
  if (clipped) {
    final view = HitTestUtils.viewOfRenderObject(element.renderObject);
    final top = SoftKeyboard.top(view);
    final cut =
        top != null && bounds.bottom > top && (target.bottom - top).abs() < 0.5;
    context =
        ', full ${_dp(bounds.width)}×${_dp(bounds.height)}dp, '
        '${cut ? "keyboard clip" : "layout clip"}'
        '${top == null ? "" : ", keyboard y=${_dp(top)}"}';
  }
  final hint = !enabled
      ? 'Check the required input state.'
      : clipped
      ? 'Keep the action above the inset or outside scrolling content.'
      : !reachable
      ? 'Check pointer blockers and overlays.'
      : 'Check VisualDensity.standard and minimumSize.';
  return {
    'passed': reachable && target.width >= 47.5 && target.height >= 47.5,
    'actual':
        'visible ${_dp(target.width)}×${_dp(target.height)}dp, '
        '${!enabled
            ? "disabled"
            : reachable
            ? "center reachable"
            : "center blocked"}$context',
    'expected':
        'Enabled touch button with a reachable center and at least 48×48dp visible. $hint',
  };
}

/// The characters `\s` matches in a RegExp.
bool _isWhitespaceUnit(int cu) =>
    cu == 0x20 ||
    (cu >= 0x09 && cu <= 0x0D) ||
    cu == 0xA0 ||
    (cu >= 0x1680 &&
        (cu == 0x1680 ||
            (cu >= 0x2000 && cu <= 0x200A) ||
            cu == 0x2028 ||
            cu == 0x2029 ||
            cu == 0x202F ||
            cu == 0x205F ||
            cu == 0x3000 ||
            cu == 0xFEFF));

// Text can fill a stretched Column while the glyphs are aligned differently.
// Use selection geometry for each line. Never put the text in the result.
List<Rect> _lines(Element element) {
  final paragraph = element.renderObject as RenderParagraph;
  final text = (paragraph.text as TextSpan).text!;
  if (text.length > 2048) return [];
  // Count non-whitespace runs and locate trimmed bounds in one O(N) scan
  // without allocating RegExpMatches.
  var runs = 0;
  var inWord = false;
  var firstNonWs = -1;
  var lastNonWs = -1;
  for (var i = 0; i < text.length; i++) {
    final ws = _isWhitespaceUnit(text.codeUnitAt(i));
    if (!ws) {
      if (firstNonWs < 0) firstNonWs = i;
      lastNonWs = i + 1;
      if (!inWord) {
        if (++runs > 192) return [];
        inWord = true;
      }
    } else {
      inWord = false;
    }
  }
  if (runs == 0) return [];
  final transform = paragraph.getTransformTo(null);
  final lines = <Rect>[];

  // Fast path: fetch trimmed selection once; for single-line text (the common
  // case), there is no soft-wrap trailing space, so 1 native call suffices.
  final fullBoxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: firstNonWs, extentOffset: lastNonWs),
  );
  if (fullBoxes.isEmpty) return lines;
  double? singleLineY;
  var multiLine = false;
  Rect? singleLocal;
  for (final box in fullBoxes) {
    final r = box.toRect();
    if (!r.isFinite || r.isEmpty) continue;
    final cy = r.center.dy;
    if (singleLineY == null) {
      singleLineY = cy;
      singleLocal = r;
    } else if ((cy - singleLineY).abs() < 1) {
      singleLocal = singleLocal!.expandToInclude(r);
    } else {
      multiLine = true;
      break;
    }
  }
  if (!multiLine) {
    if (singleLocal != null) {
      final rect = MatrixUtils.transformRect(transform, singleLocal);
      if (rect.isFinite && !rect.isEmpty) lines.add(rect);
    }
    return lines;
  }

  // Multi-line text: exclude invisible trailing spaces at soft wraps by
  // querying each non-whitespace word run (zero RegExp allocations).
  var i = firstNonWs;
  while (i < lastNonWs) {
    while (i < lastNonWs && _isWhitespaceUnit(text.codeUnitAt(i))) {
      i++;
    }
    final wordStart = i;
    while (i < lastNonWs && !_isWhitespaceUnit(text.codeUnitAt(i))) {
      i++;
    }
    if (i > wordStart) {
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: wordStart, extentOffset: i),
      )) {
        final rect = MatrixUtils.transformRect(transform, box.toRect());
        if (!rect.isFinite || rect.isEmpty) continue;
        // Bidi runs on the same line may have separate boxes.
        if (lines.isNotEmpty &&
            (rect.center.dy - lines.last.center.dy).abs() < 1) {
          lines.last = lines.last.expandToInclude(rect);
        } else {
          lines.add(rect);
        }
      }
    }
  }
  return lines;
}

_Json _emptyState(Element heading, Rect a, Element body, Rect b, bool rtl) {
  final h = _type(heading);
  final p = _type(body);
  if (h == null || p == null) {
    return {
      'reason':
          'Use two keyed plain Text widgets for the empty title and explanation.',
    };
  }
  final title = _lines(heading);
  final copy = _lines(body);
  if (title.isEmpty || copy.isEmpty) {
    return {
      'reason':
          'Use measurable text of up to 2048 characters and 192 words per block.',
    };
  }
  final gap = b.top - a.bottom;
  final lines = [...title, ...copy];
  double spread(double Function(Rect) get) {
    final values = lines.map(get).toList()..sort();
    return values.last - values.first;
  }

  final starts = spread((r) => rtl ? r.right : r.left);
  final centers = spread((r) => r.center.dx);
  final aligned = starts <= 2 || centers <= 2;
  final widest = lines.map((r) => r.width).reduce((a, b) => a > b ? a : b);
  // Font ascenders and descenders can extend outside the line box on
  // Windows even when the paragraph is fully visible. Check line centers
  // and width here. The paragraph clip and maxLines are checked below.
  bool fits(Rect line, Rect box) =>
      box.inflate(0.5).contains(line.center) && line.width <= box.width + 0.5;
  final visible =
      _fullyVisible(heading, a) &&
      _fullyVisible(body, b) &&
      !(heading.renderObject as RenderParagraph).didExceedMaxLines &&
      !(body.renderObject as RenderParagraph).didExceedMaxLines &&
      title.every((r) => fits(r, a)) &&
      copy.every((r) => fits(r, b));
  return {
    'passed':
        visible &&
        _stronger(h, p) &&
        aligned &&
        widest <= 560.5 &&
        gap >= 3.5 &&
        gap <= 24.5,
    'actual':
        '${_describe(h)} vs ${_describe(p)}, gap ${_dp(gap)}, '
        'start/center spread ${_dp(starts)}/${_dp(centers)}, widest ${_dp(widest)}dp${visible ? "" : ", clipped"}',
    'expected':
        'Stronger title, 4–24dp gap, visible lines ≤560dp with starts or centers within 2dp.',
  };
}
