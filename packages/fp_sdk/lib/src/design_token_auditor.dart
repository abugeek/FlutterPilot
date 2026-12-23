import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/rendering.dart';

import 'composition_auditor.dart';
import 'design_conventions.dart';
import 'hit_test_utils.dart';
import 'source_locator.dart';

/// Observations about app-created widgets on one screen. Collect these in the
/// layout pass so the design review and the layout findings share a frame.
/// A match only means a value agrees with a token, never how it was written.
class DesignTokenAuditor {
  DesignTokenAuditor({this.spec = const {}, this.includeSamples = false});

  final bool includeSamples;
  final _conventions = DesignConventions();

  final Map<String, dynamic> spec;
  late final _composition = CompositionAuditor(
    spec['composition'] as List? ?? const [],
  );
  final _colors = <Map<String, dynamic>>[];
  final _radii = <Map<String, dynamic>>[];
  final _spacing = <String, Map<String, dynamic>>{};
  final _mismatches = <String, Map<String, dynamic>>{};
  final _values = <String, Map<String, int>>{};
  final _sizes = <double>{};
  final _buttons = <Element>[];
  final _paragraphs = <Element, RenderParagraph>{};
  Map<String, String>? _scheme;
  int _checked = 0;
  int _colorCount = 0;
  int _radiusCount = 0;
  int _appWidgets = 0;

  static Map<String, dynamic> audit() {
    final auditor = DesignTokenAuditor();
    void visit(Element element) {
      if (HitTestUtils.isRouteBelowTop(element.widget)) return;
      auditor.observe(element);
      element.debugVisitOnstageChildren(visit);
    }

    final root = WidgetsBinding.instance.rootElement;
    if (SourceLocator.available && root != null) visit(root);
    return auditor.result();
  }

  static String _number(num n) => n == n.round() ? '${n.round()}' : '$n';

  void observe(Element element) {
    if (!SourceLocator.available) return;
    final widget = element.widget;
    if (!debugIsWidgetLocalCreation(widget)) return;
    _appWidgets++;
    _composition.observe(element);
    _conventions.observeTitle(widget);
    final type = widget.runtimeType.toString();
    String? source;
    String? at() => source ??= SourceLocator.locationOf(element);

    // Show one palette for orientation. Each widget's own (possibly
    // nested) theme is used for recommendations below.
    if (_scheme == null && widget is Text) {
      final s = Theme.of(element).colorScheme;
      _scheme = {
        'primary': _hex(s.primary),
        'surface': _hex(s.surface),
        'onSurface': _hex(s.onSurface),
      };
    }

    bool observeValue(
      String group,
      String property,
      Object value,
      String label,
    ) {
      (_values[group] ??= {}).update(label, (n) => n + 1, ifAbsent: () => 1);
      final allowed = spec[group] as List?;
      if (allowed == null) return false;
      if (allowed.contains(value)) return true;
      final location = at();
      final key = '$location/$type/$property/$value';
      final row = _mismatches.putIfAbsent(
        key,
        () => {
          'source': ?location,
          'widget': type,
          'details': '$property $label',
          'group': group,
          'count': 0,
        },
      );
      row['count'] = (row['count'] as int) + 1;
      return true;
    }

    void spacing(String property, double? v) {
      if (v == null || !v.isFinite || v <= 0) return;
      if (property != 'padding' && property != 'margin') {
        _conventions.record(element, property, '${_number(v)}dp');
      }
      final label = _number(v);
      if (observeValue('spacing', property, v, label) || v % 4 == 0) return;
      final location = at();
      if (location == null) return;
      final row = _spacing.putIfAbsent(
        '$location/$property/$v',
        () => {
          'widget': type,
          'source': location,
          'count': 0,
          'details':
              '$property $label is off the 4dp grid (nearest ${(v / 4).round() * 4})',
        },
      );
      row['count'] = (row['count'] as int) + 1;
      if (row['count'] == 3) {
        row['details'] =
            '$property $label repeats here. Check the local spacing scale before changing it.';
      }
    }

    void insets(String property, EdgeInsetsGeometry? geometry) {
      if (geometry == null) return;
      final e = geometry.resolve(
        Directionality.maybeOf(element) ?? TextDirection.ltr,
      );
      final edges = [e.left, e.top, e.right, e.bottom];
      if (edges.every((v) => v.isFinite)) {
        _conventions.record(
          element,
          property,
          '[${edges.map(_number).join(",")}]',
        );
      }
      for (final v in edges.toSet()) {
        spacing(property, v);
      }
    }

    void color(String property, Color? c) {
      if (c == null || c.a == 0) return;
      _checked++;
      final hex = _hex(c);
      if (widget is! Text) {
        _conventions.record(
          element,
          property == 'fill' ? 'fill' : 'color',
          hex,
        );
      }
      if (observeValue('colors', property, hex, hex)) return;
      final scheme = Theme.of(element).colorScheme;
      if (_tokenFor(c, scheme) != null) return;
      _colorCount++;
      if (_colors.length < 15) {
        _colors.add({
          'widget': type,
          'color': hex,
          'location': ?at(),
          'closestToken': _closestToken(c, scheme),
        });
      }
    }

    void radius(BorderRadiusGeometry? geometry) {
      if (geometry == null) return;
      final r = geometry.resolve(
        Directionality.maybeOf(element) ?? TextDirection.ltr,
      );
      final corners = {r.topLeft, r.topRight, r.bottomLeft, r.bottomRight};
      if (corners.length == 1 &&
          corners.first.x == corners.first.y &&
          corners.first.x.isFinite) {
        _conventions.record(element, 'radius', '${_number(corners.first.x)}dp');
      }
      for (final v in {
        for (final c in corners) ...[c.x, c.y],
      }) {
        if (v <= 0 || !v.isFinite) continue;
        _checked++;
        if (observeValue('radii', 'radius', v, _number(v)) ||
            v % 4 == 0 ||
            v >= 999) {
          continue;
        }
        _radiusCount++;
        if (_radii.length < 15) {
          _radii.add({
            'widget': type,
            'radius': v,
            'location': ?at(),
            'nearest': (v / 4).round() * 4,
          });
        }
      }
    }

    void decoration(Decoration? d) {
      if (d is! BoxDecoration) return;
      color('fill', d.color);
      radius(d.borderRadius);
    }

    switch (widget) {
      case Text():
        color('text color', widget.style?.color);
        final paragraph = element.renderObject;
        if (paragraph is RenderParagraph && paragraph.attached) {
          _paragraphs[element] = paragraph;
          final style = paragraph.text.style;
          final size = style?.fontSize;
          if (size != null && size.isFinite && size > 0) {
            _sizes.add(size);
            final weight = style?.fontWeight?.value;
            final span = paragraph.text;
            if (span is TextSpan && (span.children?.isEmpty ?? true)) {
              _conventions.record(
                element,
                'type',
                '${_number(size)}sp/${weight ?? 400}',
              );
              if (style?.color case final color?) {
                _conventions.record(element, 'color', _hex(color));
              }
            }
            observeValue(
              'fontSizes',
              'type',
              size,
              '${_number(size)}sp${weight == null ? '' : '/$weight'}',
            );
          }
        }
      case FloatingActionButton():
        _buttons.add(element);
      case Icon():
        color('icon color', widget.color);
      case Padding():
        insets('padding', widget.padding);
      case Flex():
        spacing('spacing', widget.spacing);
      case Wrap():
        spacing('spacing', widget.spacing);
        spacing('runSpacing', widget.runSpacing);
      case SizedBox() when widget.child == null:
        // Only a one-axis spacer in a matching Flex.
        element.visitAncestorElements((a) {
          final parent = a.widget;
          if (parent is Flex) {
            if (parent.direction == Axis.vertical && widget.width == null) {
              spacing('gap', widget.height);
            } else if (parent.direction == Axis.horizontal &&
                widget.height == null) {
              spacing('gap', widget.width);
            }
          }
          return false;
        });
      case Container():
        insets('padding', widget.padding);
        insets('margin', widget.margin);
        color('fill', widget.color);
        decoration(widget.decoration);
      case DecoratedBox():
        decoration(widget.decoration);
      case ClipRRect():
        radius(widget.borderRadius);
      case Card():
        color('fill', widget.color);
        insets('margin', widget.margin);
        final shape = widget.shape;
        if (shape is RoundedRectangleBorder) radius(shape.borderRadius);
    }
  }

  /// A full-width row behind a floating button is common. Report only
  /// overlap with laid-out text runs where the button wins the hit test.
  /// Scrolling can uncover a label, so this remains advisory.
  List<Map<String, dynamic>> _coveredText() {
    final findings = <Map<String, dynamic>>[];
    for (final button in _buttons) {
      final box = button.renderObject;
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final bounds = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
      if (!bounds.isFinite || bounds.isEmpty) continue;
      for (final MapEntry(key: element, value: paragraph)
          in _paragraphs.entries) {
        if (!paragraph.hasSize || paragraph.size.isEmpty) continue;
        final transform = paragraph.getTransformTo(null);
        final area = MatrixUtils.transformRect(
          transform,
          Offset.zero & paragraph.size,
        );
        if (!area.overlaps(bounds) ||
            element.findAncestorWidgetOfExactType<FloatingActionButton>() !=
                null) {
          continue;
        }
        final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
        final runs = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        );
        for (final run in runs) {
          final collision = MatrixUtils.transformRect(
            transform,
            run.toRect(),
          ).intersect(bounds).intersect(area);
          if (!collision.isFinite ||
              collision.width < 2 ||
              collision.height < 2 ||
              !HitTestUtils.isElementHittableAt(
                button,
                box.globalToLocal(collision.center),
              )) {
            continue;
          }
          findings.add({
            'source': ?SourceLocator.locationOf(element),
            'target': ?SourceLocator.locationOf(button),
            'details':
                '${collision.width.round()}×${collision.height.round()}dp near (${collision.center.dx.round()}, ${collision.center.dy.round()})',
          });
          break;
        }
      }
    }
    return findings;
  }

  Map<String, dynamic> result() {
    if (!SourceLocator.available ||
        WidgetsBinding.instance.rootElement == null) {
      return {
        'unavailable':
            'Design checks need a debug build with widget creation tracking.',
      };
    }
    final sizes = _sizes.toList()..sort();
    Map<String, int> common(Map<String, int> counts) {
      final entries = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return Map.fromEntries(entries.take(10));
    }

    return {
      ..._composition.result(),
      ..._conventions.result(includeSamples: includeSamples),
      'checked': _checked,
      'coveredText': _coveredText(),
      'unthemedColors': _colors,
      'unthemedColorCount': _colorCount,
      'offGridRadii': _radii,
      'offGridRadiusCount': _radiusCount,
      'spacingGridIssues': _spacing.values.take(15).toList(),
      'spacingGridIssueCount': _spacing.length,
      'typographyHierarchy': [
        for (final s in sizes.take(20)) '${_number(s)}sp',
      ],
      'design': {
        'widgets': _appWidgets,
        'scheme': ?_scheme,
        'values': {for (final e in _values.entries) e.key: common(e.value)},
        'distinct': {for (final e in _values.entries) e.key: e.value.length},
        'specChecked': spec.keys.toList(),
        'mismatches': _mismatches.values.take(15).toList(),
        'mismatchCount': _mismatches.length,
      },
    };
  }

  /// The scheme's colors by name. A token used with an opacity
  /// (`onSurface.withValues(alpha: .6)`) is still that token, so alpha is
  /// ignored when matching.
  static Map<String, Color> _tokens(ColorScheme s) => {
    'primary': s.primary,
    'onPrimary': s.onPrimary,
    'primaryContainer': s.primaryContainer,
    'onPrimaryContainer': s.onPrimaryContainer,
    'secondary': s.secondary,
    'onSecondary': s.onSecondary,
    'secondaryContainer': s.secondaryContainer,
    'onSecondaryContainer': s.onSecondaryContainer,
    'tertiary': s.tertiary,
    'onTertiary': s.onTertiary,
    'tertiaryContainer': s.tertiaryContainer,
    'onTertiaryContainer': s.onTertiaryContainer,
    'error': s.error,
    'onError': s.onError,
    'errorContainer': s.errorContainer,
    'onErrorContainer': s.onErrorContainer,
    'surface': s.surface,
    'onSurface': s.onSurface,
    'onSurfaceVariant': s.onSurfaceVariant,
    'surfaceContainerLowest': s.surfaceContainerLowest,
    'surfaceContainerLow': s.surfaceContainerLow,
    'surfaceContainer': s.surfaceContainer,
    'surfaceContainerHigh': s.surfaceContainerHigh,
    'surfaceContainerHighest': s.surfaceContainerHighest,
    'inverseSurface': s.inverseSurface,
    'onInverseSurface': s.onInverseSurface,
    'inversePrimary': s.inversePrimary,
    'outline': s.outline,
    'outlineVariant': s.outlineVariant,
    'shadow': s.shadow,
    'scrim': s.scrim,
  };

  static int _rgb(Color c) => c.toARGB32() & 0xFFFFFF;

  static String? _tokenFor(Color c, ColorScheme scheme) {
    // Fully transparent, black and white aren't brand colors.
    if (c.a == 0 || _rgb(c) == 0 || _rgb(c) == 0xFFFFFF) return 'plain';
    for (final MapEntry(:key, :value) in _tokens(scheme).entries) {
      if (_rgb(value) == _rgb(c)) return key;
    }
    return null;
  }

  static String _closestToken(Color c, ColorScheme scheme) {
    var best = 'primary';
    var bestDistance = double.infinity;
    for (final MapEntry(:key, :value) in _tokens(scheme).entries) {
      final dr = (c.r - value.r) * 255;
      final dg = (c.g - value.g) * 255;
      final db = (c.b - value.b) * 255;
      final d = dr * dr + dg * dg + db * db;
      if (d < bestDistance) {
        bestDistance = d;
        best = key;
      }
    }
    return 'colorScheme.$best';
  }

  static String _hex(Color c) =>
      '#${c.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
}
