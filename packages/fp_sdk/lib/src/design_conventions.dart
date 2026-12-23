import 'package:flutter/material.dart'; // ignore: deprecated_member_use

import 'hit_test_utils.dart';
import 'source_locator.dart';
import 'type_names.dart';

typedef _Group = ({String role, String property});

class _Sample {
  _Sample(this.element);
  final Element element;
  int count = 1;
  late final source = SourceLocator.locationOf(element);
}

/// Compare visible controls in a similar structural context. Only type names,
/// layout/style values and creation sites leave the app. Never use keys, copy,
/// field contents, routes or an object's toString() as a component identifier.
class DesignConventions {
  final _groups = <_Group, Map<String, _Sample>>{};
  bool _limited = false;

  // Dialog titles can share their nearest two wrappers with body labels.
  // Track title roots during the existing parent-first traversal. Scrollable
  // dialogs can put the owner far beyond the normal ancestor search limit.
  final _titles = Set<Widget>.identity();
  void observeTitle(Widget widget) {
    if (widget is AlertDialog && widget.title != null) {
      _titles.add(widget.title!);
    }
    if (widget is AppBar && widget.title != null) _titles.add(widget.title!);
  }

  bool _title(Element element) {
    if (!_titles.contains(element.widget)) return false;
    // A const widget may also be reused outside the title.
    return identical(
          element.findAncestorWidgetOfExactType<AlertDialog>()?.title,
          element.widget,
        ) ||
        identical(
          element.findAncestorWidgetOfExactType<AppBar>()?.title,
          element.widget,
        );
  }

  String? _role(Element element, {ThemeData? theme}) {
    if (!HitTestUtils.isElementVisible(element)) return null;
    final widget = element.widget;
    final types = [baseTypeNameOf(widget)];
    if (widget is SingleChildRenderObjectWidget && widget.child != null) {
      types.add(baseTypeNameOf(widget.child!));
    } else if (widget is Container && widget.child != null) {
      types.add(baseTypeNameOf(widget.child!));
    }
    var depth = 0;
    var parents = 0;
    var selected = false;
    var disabled = false;
    var header = widget is Text && _title(element);
    element.visitAncestorElements((parent) {
      final w = parent.widget;
      if (widget is Text && !header) {
        header =
            (w is Semantics && w.properties.header == true) || _title(parent);
      }
      if (w is Semantics) {
        selected |= w.properties.selected == true;
        disabled |= w.properties.enabled == false;
      }
      if (w is ButtonStyleButton) disabled |= !w.enabled;
      if (w is IconButton) disabled |= w.onPressed == null;
      if (parents < 2 && debugIsWidgetLocalCreation(w)) {
        types.insert(
          0,
          w is Semantics && w.properties.header == true
              ? 'Header'
              : baseTypeNameOf(w),
        );
        parents++;
      }
      // State is often declared several wrappers above a navigation label.
      return ++depth < 18 && w is! Scrollable;
    });
    if (parents == 0) return null;
    if (header && !types.contains('Header')) types.insert(0, 'Header');
    if (selected) types.insert(0, 'Selected');
    if (disabled) types.insert(0, 'Disabled');
    final dir =
        element
            .getInheritedWidgetOfExactType<Directionality>()
            ?.textDirection ??
        TextDirection.ltr;
    final resolvedTheme = theme ?? _nearestTheme(element);
    final brightness = (resolvedTheme?.brightness ?? Brightness.light).name;
    final scale =
        element
            .getInheritedWidgetOfExactType<MediaQuery>()
            ?.data
            .textScaler
            .scale(16) ??
        16;
    final role =
        '${types.join("/")} ($brightness ${dir.name} ${scale.toStringAsFixed(2)})';
    return role.length <= 160 ? role : null;
  }

  static ThemeData? _nearestTheme(Element element) {
    ThemeData? found;
    element.visitAncestorElements((a) {
      final w = a.widget;
      if (w is Theme) {
        found = w.data;
        return false;
      }
      return true;
    });
    return found;
  }

  // A single widget can contribute several properties. Resolve its visibility
  // and context once. Don't retain this frame's elements between tool calls.
  Element? _last;
  String? _lastRole;

  void record(
    Element element,
    String property,
    String value, {
    ThemeData? theme,
  }) {
    if (_last != element) {
      _last = element;
      _lastRole = _role(element, theme: theme);
    }
    final role = _lastRole;
    if (role == null) return;
    final key = (role: role, property: property);
    if (_groups.length >= 128 && !_groups.containsKey(key)) {
      _limited = true;
      return;
    }
    final samples = _groups[key] ??= {};
    if (samples.length >= 12 && !samples.containsKey(value)) {
      _limited = true;
      return;
    }
    final sample = samples[value];
    if (sample == null) {
      samples[value] = _Sample(element);
    } else {
      sample.count++;
    }
  }

  Map<String, dynamic> result({required bool includeSamples}) {
    final drift = <Map<String, dynamic>>[];
    final rows = <Map<String, dynamic>>[];
    var omitted = 0;
    final groups = _groups.entries.toList();
    if (includeSamples) {
      // Rank whole groups, never the first N values. Cutting a mixed group
      // in half would make the remaining value look unanimous.
      final support = {
        for (final entry in groups)
          entry.key: entry.value.values.fold<int>(0, (n, s) => n + s.count),
      };
      groups.sort((a, b) {
        final byCount = support[b.key]!.compareTo(support[a.key]!);
        if (byCount != 0) return byCount;
        final byRole = a.key.role.compareTo(b.key.role);
        return byRole != 0 ? byRole : a.key.property.compareTo(b.key.property);
      });
    }
    for (final entry in groups) {
      final group = entry.key;
      final samples = entry.value;
      if (includeSamples && rows.length + samples.length > 48) {
        omitted++;
      } else if (includeSamples) {
        for (final MapEntry(:key, :value) in samples.entries) {
          rows.add({
            'role': group.role,
            'property': group.property,
            'value': key,
            'count': value.count,
            'source': ?value.source,
          });
        }
      }
      // Multiple common variants usually mean different control states.
      // Never suggest copying another control's active or disabled color.
      if (samples.length != 2 ||
          group.property == 'color' ||
          group.property == 'fill') {
        continue;
      }
      final common = samples.entries
          .where((e) => e.value.count >= 3)
          .firstOrNull;
      final other = samples.entries
          .where((e) => e.value.count == 1)
          .firstOrNull;
      if (common == null || other == null || drift.length >= 8) continue;
      drift.add({
        'widget': group.role.split(' (').first,
        'source': ?other.value.source,
        'details':
            '${group.property} ${other.key}, ${common.value.count} peers use ${common.key}',
      });
    }
    return {
      if (drift.isNotEmpty) 'peerDrift': drift,
      if (includeSamples)
        'conventions': {
          'rows': rows,
          'truncated': _limited,
          if (omitted > 0) 'omitted': omitted,
        },
    };
  }
}
