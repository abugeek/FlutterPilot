part of 'composition_auditor.dart';

// An explicit contract for a uniform label/value list. A selected item,
// a status tint, or an emphasized total should be left out of the rule.
// Measure the laid out text runs, not the outer Expanded widgets.
typedef _Cell = ({
  Rect box,
  Rect ink,
  double edge,
  _Type type,
  int color,
  bool clipped,
});

int? _inkColor(RenderParagraph paragraph) {
  final style = paragraph.text.style!;
  final paint = style.foreground;
  if (paint?.shader != null || paint?.colorFilter != null) return null;
  final color = paint?.color ?? style.color;
  if (color == null) return null;
  var alpha = color.a;
  for (RenderObject? p = paragraph; p != null; p = p.parent) {
    if (p is RenderOpacity) alpha *= p.opacity;
    if (p is RenderAnimatedOpacity) alpha *= p.opacity.value;
  }
  return ((alpha * 255).round().clamp(0, 255) << 24) |
      (color.toARGB32() & 0xffffff);
}

String _hexInk(int color) =>
    '#${color.toRadixString(16).padLeft(8, '0').toUpperCase()}';

// Use the most common style in each column. The first row may be the outlier.
int _typical(List<int> indices, Object Function(int) property) {
  final frequency = <Object, int>{};
  for (final i in indices) {
    frequency.update(property(i), (n) => n + 1, ifAbsent: () => 1);
  }
  return indices.reduce(
    (a, b) => frequency[property(b)]! > frequency[property(a)]! ? b : a,
  );
}

({int target, int peer, String values})? _roleMismatch(
  List<_Cell> cells,
  List<int> role, {
  required bool type,
}) {
  Object property(int i) => type ? cells[i].type : cells[i].color;
  String describe(int i) =>
      type ? _describe(cells[i].type) : _hexInk(cells[i].color);
  final peer = _typical(role, property);
  for (final i in role) {
    if (property(i) != property(peer)) {
      return (
        target: i,
        peer: peer,
        values: '${describe(i)} vs ${describe(peer)}',
      );
    }
  }
  return null;
}

// Share line geometry and opacity checks across both keyed text patterns.
String? _readTextCells(
  List<(Element, Rect)> items,
  List<_Cell> cells,
  bool rtl, {
  required bool trailingValues,
}) {
  for (final (i, (element, box)) in items.indexed) {
    final type = _type(element);
    if (type == null) {
      return 'Key ${i + 1} needs plain Text with a measurable style.';
    }
    final paragraph = element.renderObject as RenderParagraph;
    final color = _inkColor(paragraph);
    final lines = _lines(element);
    if (color == null || lines.isEmpty) {
      return 'Key ${i + 1} needs measurable lines and a solid text color.';
    }
    final ink = lines.reduce((a, b) => a.expandToInclude(b));
    final left = (i.isEven || !trailingValues) != rtl;
    cells.add((
      box: box,
      ink: ink,
      edge: left ? ink.left : ink.right,
      type: type,
      color: color,
      clipped:
          !_fullyVisible(element, box) ||
          paragraph.didExceedMaxLines ||
          (color >> 24) == 0 ||
          lines.any(
            (r) =>
                !box.inflate(0.5).contains(r.center) ||
                r.width > box.width + 0.5,
          ),
    ));
  }
  return null;
}

_Json _summaryRows(List<(Element, Rect)> items, bool rtl) {
  if (items.length < 6 || items.length > 12 || items.length.isOdd) {
    return {'reason': 'Use 3–6 label and value pairs.'};
  }
  final cells = <_Cell>[];
  final reason = _readTextCells(items, cells, rtl, trailingValues: true);
  if (reason != null) return {'reason': reason};
  final count = cells.length ~/ 2;
  _Json issue(int target, int reference, String actual, String expected) => {
    'passed': false,
    'targetIndex': target,
    'referenceIndex': reference,
    'source': ?SourceLocator.locationOf(items[target].$1),
    'reference': ?SourceLocator.locationOf(items[reference].$1),
    'actual':
        'Row ${target ~/ 2 + 1} ${target.isEven ? "label" : "value"}: $actual',
    'expected': expected,
  };

  final rows = <Rect>[];
  final gaps = <double>[];
  for (var i = 0; i < cells.length; i += 2) {
    final a = cells[i], b = cells[i + 1];
    for (final index in [i, i + 1]) {
      if (cells[index].clipped) {
        return issue(
          index,
          (index + 2) % cells.length,
          'clipped or invisible',
          'Show all text. Allow wrapping and check parent constraints.',
        );
      }
    }
    final space = rtl ? a.ink.left - b.ink.right : b.ink.left - a.ink.right;
    if (space < 7.5) {
      return issue(
        i + 1,
        i,
        '${_dp(space)}dp between columns',
        'Leave at least 8dp between the label and value in reading order.',
      );
    }
    // A wrapped label can have its value top-, center- or baseline-aligned.
    if (a.box.bottom <= b.box.top || b.box.bottom <= a.box.top) {
      return issue(
        i + 1,
        i,
        'value outside the label row',
        'Keep each label and value together on a shared row.',
      );
    }
    final row = a.box.expandToInclude(b.box);
    if (rows.isNotEmpty) {
      final gap = row.top - rows.last.bottom;
      if (gap < 3.5) {
        return issue(
          i,
          i - 2,
          '${_dp(gap)}dp after row ${i ~/ 2}',
          'Keep rows in reading order with at least 4dp of vertical separation.',
        );
      }
      gaps.add(gap);
    }
    rows.add(row);
  }

  for (final offset in [0, 1]) {
    final column = [for (var i = offset; i < cells.length; i += 2) i];
    for (final type in [true, false]) {
      final diff = _roleMismatch(cells, column, type: type);
      if (diff == null) continue;
      return issue(
        diff.target,
        diff.peer,
        '${diff.values} in row ${diff.peer ~/ 2 + 1}',
        type
            ? 'Match the column’s scaled size and weight.'
            : 'Match the column’s text color and opacity. Exclude intentionally tinted statuses.',
      );
    }
    final sorted = [...column]
      ..sort((a, b) => cells[a].edge.compareTo(cells[b].edge));
    final median = sorted[sorted.length ~/ 2];
    final center = cells[median].edge;
    final left = sorted.first, right = sorted.last;
    final spread = cells[right].edge - cells[left].edge;
    if (spread > 2) {
      final target = center - cells[left].edge > cells[right].edge - center
          ? left
          : right;
      return issue(
        target,
        median,
        '${_dp(spread)}dp spread in column ${offset == 0 ? "starts" : "ends"}',
        'Align label starts and value ends within 2dp. Check directional padding and text alignment.',
      );
    }
  }
  final sorted = [...gaps]..sort();
  if (sorted.last - sorted.first > 2) {
    final typical = sorted[(sorted.length - 1) ~/ 2];
    final index = typical - sorted.first > sorted.last - typical
        ? gaps.indexOf(sorted.first)
        : gaps.lastIndexOf(sorted.last);
    return issue(
      (index + 1) * 2,
      index * 2,
      'gap ${_dp(gaps[index])}dp, range ${_dp(sorted.first)}–${_dp(sorted.last)}dp',
      'Use one vertical gap between row boxes, within 2dp. Account for wrapped labels.',
    );
  }
  return {
    'passed': true,
    'actual':
        '$count visible pairs, gaps ${_dp(sorted.first)}–${_dp(sorted.last)}dp, aligned, type and ink consistent per column',
    'expected':
        'Aligned texts, matching column styles, even row gaps and 8dp column clearance.',
  };
}

// Advisory discovery is intentionally narrower than the keyed rule. A
// short run of label + numeric Text rows is plausible without knowing the
// language. Ignore headers, controls, mixed content, and partial groups.
final _numberValue = RegExp(r'^[+-]?\d+(?:[.,]\d+)*%?$');

Element _unwrap(Element element) {
  for (var i = 0; i < 4; i++) {
    final w = element.widget;
    if (w is! Padding &&
        w is! Flexible &&
        w is! MergeSemantics &&
        w is! Align &&
        w is! Opacity) {
      break;
    }
    Element? next;
    element.debugVisitOnstageChildren((child) => next = child);
    if (next == null) break;
    element = next!;
  }
  return element;
}

List<Element>? _numericPair(Element element) {
  final row = _unwrap(element);
  final widget = row.widget;
  if (widget is! Row || widget.children.length > 4) return null;
  final cells = <Element>[];
  row.debugVisitOnstageChildren((child) {
    final w = child.widget;
    if (w is Spacer || (w is SizedBox && w.child == null)) return;
    cells.add(_unwrap(child));
  });
  if (cells.length != 2) return null;
  final a = cells.first.widget, b = cells.last.widget;
  if (a is! Text ||
      b is! Text ||
      a.data == null ||
      b.data == null ||
      a.data!.length > 160 ||
      b.data!.length > 32 ||
      !_numberValue.hasMatch(b.data!.trim()) ||
      _numberValue.hasMatch(a.data!.trim())) {
    return null;
  }
  return cells;
}

extension on CompositionAuditor {
  void _discoverRows(Element column) {
    final items = <Element>[];
    void flush() {
      if (items.length >= 6 && items.length <= 12 && _groupsLeft > 0) {
        _groupsLeft--;
        final boxes = <(Element, Rect)>[];
        for (final item in items) {
          final key = item.widget.key;
          if (key is ValueKey<String> && _declared.contains(key.value)) break;
          final box = _bounds(item);
          if (box == null) break;
          boxes.add((item, box));
        }
        if (boxes.length == items.length) {
          final issue = _summaryRows(
            boxes,
            Directionality.maybeOf(column) == TextDirection.rtl,
          );
          if (issue['passed'] == false) {
            _suggest(
              'summaryDrift',
              items[issue['targetIndex']],
              '${issue["actual"]}. ${issue["expected"]}',
            );
          }
        }
      }
      items.clear();
    }

    column.debugVisitOnstageChildren((element) {
      final w = element.widget;
      if (w is Divider || (w is SizedBox && w.child == null)) return;
      final pair = _numericPair(element);
      if (pair == null) {
        flush();
      } else {
        items.addAll(pair);
      }
    });
    flush();
  }
}
