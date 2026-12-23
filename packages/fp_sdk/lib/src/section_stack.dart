part of 'composition_auditor.dart';

// Compare the actual spaces after layout. A 16dp space between every block
// can look perfectly regular while separating a heading from its own copy.
typedef _SectionIssue = ({
  int target,
  int peer,
  String actual,
  String expected,
});

_SectionIssue? _sectionSpacing(List<Rect> boxes, {bool inferred = false}) {
  double gap(int i) => boxes[i].top - boxes[i - 1].bottom;
  final inside = [for (var i = 1; i < boxes.length; i += 2) gap(i)];
  final between = [for (var i = 2; i < boxes.length; i += 2) gap(i)];
  for (final (i, space) in between.indexed) {
    final a = inside[i], b = inside[i + 1];
    final larger = a > b ? a : b;
    // Inference needs stronger evidence than an explicit design contract.
    // Skip overlaps, very dense layouts and deliberately wide separations.
    if (inferred && (space < 0 || larger < 4 || larger > 32)) continue;
    if (space < larger + (inferred ? 0.5 : 7.5)) {
      return (
        target: 2 * i + 2,
        peer: 2 * i + 1,
        actual:
            '${_dp(space)}dp between sections vs ${_dp(a)}/${_dp(b)}dp within',
        expected:
            'Keep each heading near its body. Leave at least 8dp more between sections than within either pair.',
      );
    }
  }
  if (inferred) return null;
  for (final (i, space) in inside.indexed) {
    if (space < 3.5 || space > 16.5) {
      return (
        target: i * 2 + 1,
        peer: i * 2,
        actual: '${_dp(space)}dp below heading',
        expected: 'Leave 4–16dp between a heading and its body.',
      );
    }
  }
  for (final (offset, gaps) in [(1, inside), (2, between)]) {
    final sorted = [...gaps]..sort();
    if (sorted.last - sorted.first <= 2) continue;
    final median = sorted[(sorted.length - 1) ~/ 2];
    final extreme = median - sorted.first > sorted.last - median
        ? sorted.first
        : sorted.last;
    final target = 2 * gaps.lastIndexOf(extreme) + offset;
    return (
      target: target,
      peer: target - 1,
      actual:
          '${_dp(extreme)}dp gap, range ${_dp(sorted.first)}–${_dp(sorted.last)}dp',
      expected:
          'Match gaps ${offset == 1 ? "within" : "between"} sections within 2dp, allowing for wrapped text.',
    );
  }
  return null;
}

_Json _sectionStack(List<(Element, Rect)> items, bool rtl) {
  if (items.length < 4 || items.length > 12 || items.length.isOdd) {
    return {'reason': 'Use 2–6 heading and body pairs.'};
  }
  final cells = <_Cell>[];
  final reason = _readTextCells(items, cells, rtl, trailingValues: false);
  if (reason != null) return {'reason': reason};

  // Keep the first example per role and category. A builder gets the other issues
  // in the same response, even if only one pair can have source locations.
  final issues = <(String, _SectionIssue)>[];
  void add(String kind, _SectionIssue issue) => issues.add((kind, issue));
  for (final (i, cell) in cells.indexed) {
    if (cell.clipped) {
      add('visibility', (
        target: i,
        peer: i ^ 1,
        actual: 'clipped or invisible',
        expected:
            'Show all lines of each heading and body. Check parent constraints and opacity.',
      ));
      break;
    }
  }
  final spacing = _sectionSpacing([for (final cell in cells) cell.box]);
  if (spacing != null) add('spacing', spacing);
  for (var i = 0; i < cells.length; i += 2) {
    final heading = cells[i].type, body = cells[i + 1].type;
    if (!_stronger(heading, body)) {
      add('hierarchy', (
        target: i,
        peer: i + 1,
        actual: '${_describe(heading)} vs ${_describe(body)}',
        expected:
            'Use larger type or the same size with heavier weight for headings${_suggestRole(items[i].$1, body)}.',
      ));
      break;
    }
  }
  final ordered = List.generate(cells.length, (i) => i)
    ..sort((a, b) => cells[a].edge.compareTo(cells[b].edge));
  final middle = ordered[ordered.length ~/ 2];
  final left = cells[ordered.first].edge, right = cells[ordered.last].edge;
  if (right - left > 2) {
    add('alignment', (
      target: cells[middle].edge - left > right - cells[middle].edge
          ? ordered.first
          : ordered.last,
      peer: middle,
      actual: '${_dp(right - left)}dp spread in text starts',
      expected:
          'Align leading text edges within 2dp. Check directional padding and TextAlign.',
    ));
  }
  for (final offset in [0, 1]) {
    final role = [for (var i = offset; i < cells.length; i += 2) i];
    for (final type in [true, false]) {
      final diff = _roleMismatch(cells, role, type: type);
      if (diff == null) continue;
      add(type ? 'type' : 'color', (
        target: diff.target,
        peer: diff.peer,
        actual: '${diff.values} in section ${diff.peer ~/ 2 + 1}',
        expected: type
            ? 'Match scaled size and weight across the same role.'
            : 'Use consistent text color and opacity across the same role.',
      ));
    }
  }
  if (issues.isEmpty) {
    return {
      'passed': true,
      'actual':
          '${cells.length ~/ 2} aligned sections with distinct headings, matching styles and grouped spacing',
      'expected':
          'Visible headings and bodies with consistent roles, starts and gaps.',
    };
  }
  final issue = issues.first.$2;
  final target = issue.target, peer = issue.peer;
  String label(int i) => '${i.isEven ? "heading" : "body"} ${i ~/ 2 + 1}';
  final others = <int, List<String>>{};
  for (final (kind, other) in issues.skip(1)) {
    (others[other.target] ??= []).add(kind);
  }
  final more = [
    for (final e in others.entries) '${label(e.key)} ${e.value.join("/")}',
  ].join(', ');
  var actual =
      'Section ${target ~/ 2 + 1} ${target.isEven ? "heading" : "body"}: ${issue.actual}';
  if (more.isNotEmpty) {
    // The CLI accepts up to 160 characters per measurement.
    final detail = '$actual. Also check $more';
    if (detail.length <= 160) {
      actual = detail;
    } else {
      final short =
          '$actual. Also check ${others.values.expand((kinds) => kinds).toSet().join(", ")}';
      if (short.length <= 160) actual = short;
    }
  }
  return {
    'passed': false,
    'targetIndex': target,
    'referenceIndex': peer,
    'source': ?SourceLocator.locationOf(items[target].$1),
    'reference': ?SourceLocator.locationOf(items[peer].$1),
    'actual': actual,
    'expected': issue.expected,
  };
}

// Only infer a complete run of 3–6 repeated pairs. Ignore dividers,
// controls, partial screens and complex widgets. No copy is collected.
extension _SectionDiscovery on CompositionAuditor {
  void _discoverSections(Element column) {
    List<Element> content(Element e) {
      final children = <Element>[];
      e.debugVisitOnstageChildren((child) {
        final w = child.widget;
        if (w is SizedBox && w.child == null) return;
        final node = _unwrap(child);
        final wrapper = node.widget;
        if (wrapper is Semantics &&
            wrapper.properties.header == true &&
            children.length.isEven) {
          node.debugVisitOnstageChildren(
            (heading) => children.add(_unwrap(heading)),
          );
        } else {
          children.add(node);
        }
      });
      return children;
    }

    final children = content(column);
    final items = <Element>[];
    if (children.length >= 3 &&
        children.length <= 6 &&
        children.every((e) => e.widget is Column)) {
      for (final child in children) {
        if ((child.widget as Column).children.length > 4) return;
        final pair = content(child);
        if (pair.length != 2) return;
        items.addAll(pair);
      }
    } else if (children.length >= 6 &&
        children.length <= 12 &&
        children.length.isEven) {
      items.addAll(children);
    } else {
      return;
    }
    final boxes = <Rect>[];
    final types = <_Type>[];
    for (final (i, item) in items.indexed) {
      final key = item.widget.key;
      if (key is ValueKey<String> && _declared.contains(key.value)) return;
      final type = _type(item);
      if (type == null || (i >= 2 && type != types[i % 2])) return;
      if (i == 1 && !_stronger(types.first, type)) return;
      types.add(type);
      final box = _bounds(item);
      if (box == null ||
          !_fullyVisible(item, box) ||
          (item.renderObject as RenderParagraph).didExceedMaxLines ||
          (boxes.isNotEmpty && box.top < boxes.last.bottom)) {
        return;
      }
      boxes.add(box);
    }
    final issue = _sectionSpacing(boxes, inferred: true);
    if (issue != null) {
      _suggest(
        'sectionSpacing',
        items[issue.target],
        'Section ${issue.target ~/ 2 + 1}: ${issue.actual}. ${issue.expected}',
      );
    }
  }
}
