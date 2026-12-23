import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/rendering.dart';

import 'hit_test_utils.dart';
import 'soft_keyboard.dart';
import 'source_locator.dart';
import 'type_names.dart';
import 'onstage.dart';

part 'composition_patterns.dart';
part 'summary_rows.dart';
part 'section_stack.dart';
part 'screen_composition.dart';
part 'list_composition.dart';
part 'panel_composition.dart';
part 'grid_composition.dart';

typedef _Json = Map<String, dynamic>;
typedef _Type = ({double size, int weight});

final _trailingZeros = RegExp(r'\.?0+$');

String _dp(double value) =>
    value.toStringAsFixed(2).replaceFirst(_trailingZeros, '');

bool _isRtl(Element element) =>
    element.getInheritedWidgetOfExactType<Directionality>()?.textDirection ==
    TextDirection.rtl;

/// Reads the enclosing [ThemeData] without registering a dependency on
/// [element] (avoids forcing extra rebuilds on subsequent scale/theme sweeps).
ThemeData _themeOfWithoutDepend(Element element) {
  ThemeData? found;
  element.visitAncestorElements((a) {
    final w = a.widget;
    if (w is Theme) {
      found = w.data;
      return false;
    }
    return true;
  });
  final theme = found ?? ThemeData.fallback();
  final mat = Localizations.of<MaterialLocalizations>(
    element,
    MaterialLocalizations,
  );
  final category = mat?.scriptCategory ?? ScriptCategory.englishLike;
  return ThemeData.localize(theme, theme.typography.geometryThemeFor(category));
}

_Type? _type(Element element) {
  final paragraph = element.renderObject;
  if (element.widget is! Text || paragraph is! RenderParagraph) return null;
  final span = paragraph.text;
  if (span is! TextSpan ||
      (span.children?.isNotEmpty ?? false) ||
      (span.text?.trim().isEmpty ?? true)) {
    return null;
  }
  final size = span.style?.fontSize;
  if (size == null || !size.isFinite || size <= 0) return null;
  final scaled = paragraph.textScaler.scale(size);
  if (!scaled.isFinite || scaled <= 0) return null;
  return (size: scaled, weight: span.style?.fontWeight?.value ?? 400);
}

bool _stronger(_Type heading, _Type body) =>
    heading.size > body.size ||
    (heading.size == body.size && heading.weight > body.weight);

String _describe(_Type style) => '${_dp(style.size)}dp/${style.weight}';

// Suggest the smallest stronger heading role in the local theme, including
// nested themes and the paragraph's own nonlinear text scaling.
String _suggestRole(Element heading, _Type body) {
  final text = _themeOfWithoutDepend(heading).textTheme;
  final scaler = (heading.renderObject as RenderParagraph).textScaler;
  _Type? best;
  var suggestion = '';
  for (final (role, style) in [
    ('titleSmall', text.titleSmall),
    ('titleMedium', text.titleMedium),
    ('titleLarge', text.titleLarge),
    ('headlineSmall', text.headlineSmall),
    ('headlineMedium', text.headlineMedium),
    ('headlineLarge', text.headlineLarge),
  ]) {
    final size = style?.fontSize;
    if (size == null || !size.isFinite || size <= 0) continue;
    final type = (
      size: scaler.scale(size),
      weight: style?.fontWeight?.value ?? 400,
    );
    if (!type.size.isFinite || !_stronger(type, body)) continue;
    if (best == null || _stronger(best, type)) {
      best = type;
      suggestion = '. Consider textTheme.$role (${_describe(type)})';
    }
  }
  return suggestion;
}

Rect? _bounds(Element element) => HitTestUtils.boundsAndVisible(element)?.full;

/// Full bounds only when the element is completely unclipped inside its
/// viewport and ancestors, computed in a single O(depth) pass.
Rect? _fullyVisibleBounds(Element element) {
  final pair = HitTestUtils.boundsAndVisible(element);
  if (pair == null) return null;
  return pair.visible.width >= pair.full.width - 0.5 &&
          pair.visible.height >= pair.full.height - 0.5
      ? pair.full
      : null;
}

Rect? _boxBounds(Element element) {
  final box = element.renderObject as RenderBox;
  final rect = MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
  return rect.isFinite && !rect.isEmpty ? rect : null;
}

/// One result per requested relationship in the current frame. Never scroll,
/// search by copy, or retain the Elements after this audit.
class CompositionAuditor {
  CompositionAuditor(this.rules) {
    for (final rule in rules) {
      for (final key in rule['keys']) {
        _matches[key] = [];
        if (rule['check'] == 'summaryRows' || rule['check'] == 'sectionStack') {
          _declared.add(key);
        }
        if (rule['check'] == 'primaryAction') _clipped[key] = [];
      }
    }
  }

  final List rules;
  final _declared = <String>{};
  int _groupsLeft = 8;
  int _sectionColumnsLeft = 48;
  final _matches = <String, List<(Element, Rect)>>{};
  final _clipped = <String, List<(Element, Rect)>>{};
  final _suggestions = <String, _Json>{};
  Element? _heading;
  final _lists = <Element, List<(Element, Element?)>>{};
  int _tilesLeft = 48;
  final _panels = <Element, _Panel>{};
  final _panelGroups = <Element, List<_Panel>>{};
  int _panelsLeft = 64;
  final _cells = <Element, List<Element>>{};
  int _cellsLeft = 48;
  int _fieldsLeft = 48;
  int _paragraphsLeft = 128;
  int _navLeft = 128;
  final _fields = <Element, List<Element>>{};

  void observe(Element element) {
    final widget = element.widget;
    final key = widget.key;
    if (key is ValueKey<String> && _matches.containsKey(key.value)) {
      final bounds = _bounds(element);
      if (bounds != null) {
        _matches[key.value]!.add((element, bounds));
      } else if (_clipped.containsKey(key.value) &&
          HitTestUtils.fullyClipped(element)) {
        final box = _boxBounds(element);
        if (box != null) _clipped[key.value]!.add((element, box));
      }
    }
    if (widget is Text) {
      _reviewParagraph(element, widget);
      // Restrict inference to an explicitly declared header and the next
      // aligned paragraph. A font inventory alone cannot establish roles.
      final heading = _heading;
      _heading = null;
      var remaining = 5;
      element.visitAncestorElements((parent) {
        final w = parent.widget;
        if (w is Semantics && w.properties.header == true) _heading = element;
        return --remaining > 0 && (w is Padding || w is Align || w is SizedBox);
      });
      if (heading != null && _heading == null) _reviewType(heading, element);
    } else {
      _collectField(element);
    }
    if (_cellsLeft > 0 && widget is Column && widget.children.length == 2) {
      _collectCell(element);
    }
    if (_panelsLeft > 0) _collectPanel(element);
    if (_tilesLeft > 0 && _isListTile(widget)) _collectTile(element);
    if (widget is Column &&
        widget.children.length >= 3 &&
        widget.children.length <= 32 &&
        _groupsLeft > 0) {
      _discoverRows(element);
    }
    if (widget is Column &&
        widget.children.length >= 3 &&
        widget.children.length <= 24 &&
        _sectionColumnsLeft > 0) {
      _sectionColumnsLeft--;
      _discoverSections(element);
    }
    if (widget is Flex && widget.children.length >= 5) {
      _reviewGaps(element, widget);
    }
  }

  void _suggest(String kind, Element element, String details) {
    final source = SourceLocator.locationOf(element);
    if (source == null) return;
    final key = '$kind/$source/$details';
    final existing = _suggestions[key];
    if (existing != null) {
      existing['count'] = (existing['count'] as int? ?? 1) + 1;
      return;
    }
    _suggestions[key] = {
      'widget': typeNameOf(element.widget),
      'source': source,
      'kind': kind,
      'details': details,
    };
  }

  void _reviewType(Element heading, Element body) {
    final a = _type(heading);
    final b = _type(body);
    if (a == null || b == null || _stronger(a, b)) return;
    final h = _bounds(heading);
    final p = _bounds(body);
    if (h == null || p == null || p.top < h.bottom || p.top - h.bottom > 32) {
      return;
    }
    final rtl = _isRtl(heading);
    final offset = rtl ? p.right - h.right : p.left - h.left;
    if (offset.abs() > 1) return;
    _suggest(
      'weakHierarchy',
      heading,
      'header ${_describe(a)} vs following text ${_describe(b)} (scaled size/weight)${_suggestRole(heading, b)}',
    );
  }

  // Look only for one small outlier between repeated siblings. Large
  // section breaks, mixed rows and distributed free space are intentional
  // often enough that no default advice is warranted.
  void _reviewGaps(Element element, Flex flex) {
    if (flex.mainAxisAlignment != MainAxisAlignment.start) return;
    final peers = <Element>[];
    element.visitOnstageChildren((child) {
      final w = child.widget;
      if (w is SizedBox && w.child == null) return;
      peers.add(child);
    });
    if (peers.length < 5 ||
        peers.any(
          (e) => e.widget.runtimeType != peers.first.widget.runtimeType,
        )) {
      return;
    }
    final vertical = flex.direction == Axis.vertical;
    final rects = <Rect>[];
    for (final peer in peers) {
      final rect = _bounds(peer);
      if (rect == null) return;
      rects.add(rect);
    }
    rects.sort(
      (a, b) => vertical ? a.top.compareTo(b.top) : a.left.compareTo(b.left),
    );
    final gaps = <int>[];
    for (var i = 1; i < rects.length; i++) {
      final a = rects[i - 1], b = rects[i];
      final gap = vertical ? b.top - a.bottom : b.left - a.right;
      if (gap < 0 || (gap - gap.round()).abs() > 0.1) return;
      gaps.add(gap.round());
    }
    final common = gaps.first == gaps[1] ? gaps.first : gaps[2];
    final unusual = gaps.where((gap) => gap != common).toList();
    if (common < 4 || unusual.length != 1) return;
    final diff = (unusual.single - common).abs();
    if (diff < 2 || diff > 8) return;
    _suggest(
      'unevenGaps',
      element,
      '${vertical ? "vertical" : "horizontal"} gap ${gaps.indexOf(unusual.single) + 1} is ${unusual.single}dp, ${gaps.length - 1} peers use ${common}dp',
    );
  }

  static const _suggestionKinds = [
    'weakHierarchy',
    'cardStack',
    'panelGutters',
    'panelAlignment',
    'nestedPanels',
    'gridAlignment',
    'gridSpace',
    'rowAlignment',
    'unevenGaps',
    'summaryDrift',
    'sectionSpacing',
    'textHeight',
    'smallNavigation',
    'narrowText',
    'fieldAlignment',
  ];

  Map<String, dynamic> result() {
    _reviewFields();
    _reviewLists();
    _reviewPanels();
    _reviewGrids();
    final grouped = <String, List<_Json>>{};
    for (final row in _suggestions.values) {
      final list = grouped[row['kind'] as String] ??= [];
      if (list.length < 12) list.add(row);
    }
    return {
      for (final kind in _suggestionKinds) kind: ?grouped[kind],
      if (rules.isNotEmpty)
        'composition': [
          for (final (i, rule) in rules.indexed)
            {'rule': i + 1, 'check': rule['check'], ..._measure(rule)},
        ],
    };
  }

  _Json _measure(Map rule) {
    final keys = rule['keys'] as List;
    // Visible matches always win. A single fully clipped action is a
    // measured failure, never a candidate for a tap or a successful check.
    if (rule['check'] == 'primaryAction' &&
        _matches[keys.first]!.isEmpty &&
        _clipped[keys.first]?.length == 1) {
      final (element, bounds) = _clipped[keys.first]!.single;
      return {
        'source': ?SourceLocator.locationOf(element),
        ..._primaryAction(element, bounds, fullyClipped: true),
      };
    }
    for (final (i, key) in keys.indexed) {
      final candidates = _matches[key]!;
      if (candidates.length != 1) {
        return {
          'reason':
              'Key ${i + 1} has ${candidates.length} visible matches. Use a unique ValueKey<String>.',
        };
      }
    }
    final (first, a) = _matches[keys.first]!.single;
    final (last, b) = _matches[keys.last]!.single;
    final check = rule['check'];
    final rtl = _isRtl(first);
    if (check == 'sectionStack') {
      return _sectionStack([
        for (final key in keys) _matches[key]!.single,
      ], rtl);
    }
    if (check == 'summaryRows') {
      return _summaryRows([for (final key in keys) _matches[key]!.single], rtl);
    }
    final info = {
      'source': ?SourceLocator.locationOf(last),
      if (first != last) 'reference': ?SourceLocator.locationOf(first),
    };
    if (check == 'fieldPair') {
      return {...info, ..._fieldPair(first, a, last, b, rtl)};
    }
    if (check == 'primaryAction') {
      return {...info, ..._primaryAction(first, a)};
    }
    if (check == 'emptyState') {
      return {...info, ..._emptyState(first, a, last, b, rtl)};
    }
    if (check == 'hierarchy') {
      final h = _type(first);
      final body = _type(last);
      if (h == null || body == null) {
        return {
          'reason': 'Use two keyed plain Text widgets with measurable styles.',
        };
      }
      final passed = _stronger(h, body);
      return {
        ...info,
        'passed': passed,
        'actual': '${_describe(h)} vs ${_describe(body)}',
        'expected':
            'larger heading or equal scaled size with heavier weight${passed ? '' : _suggestRole(first, body)}',
      };
    }
    final actual = switch (check) {
      'start' => rtl ? b.right - a.right : b.left - a.left,
      'top' => b.top - a.top,
      'gapY' => b.top - a.bottom,
      'gapX' => rtl ? a.left - b.right : b.left - a.right,
      'maxWidth' => a.width,
      _ => throw ArgumentError('Unknown composition check'),
    };
    final expected = (rule['dp'] as num? ?? 0).toDouble();
    final limit = check == 'maxWidth';
    return {
      ...info,
      'passed': limit
          ? actual <= expected + 0.5
          : (actual - expected).abs() <= 0.5,
      'actual': '${_dp(actual)}dp',
      'expected': '${limit ? "≤" : ""}${_dp(expected)}dp',
    };
  }
}
