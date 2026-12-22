import 'dart:convert';

import 'package:crypto/crypto.dart';

// Keep this validation in sync with fp_cli visual_review.dart. Both entry points must
// reject invalid rules before a tool changes the app's viewport.
void _validateComposition(Object? rules) {
  if (rules is! List || rules.isEmpty || rules.length > 8) {
    throw const FormatException('Specify 1–8 designSpec.composition rules.');
  }
  for (final rule in rules) {
    if (rule is! Map ||
        !rule.keys.every(const {'keys', 'check', 'dp', 'at'}.contains) ||
        !const {
          'start',
          'top',
          'gapX',
          'gapY',
          'maxWidth',
          'hierarchy',
          'fieldPair',
          'summaryRows',
          'sectionStack',
          'emptyState',
          'primaryAction',
        }.contains(rule['check'])) {
      throw const FormatException(
        'Use start, top, gapX, gapY, maxWidth, hierarchy, fieldPair, summaryRows, sectionStack, emptyState or primaryAction with keys.',
      );
    }
    if (rule.containsKey('at') &&
        (rule['at'] is! String || (rule['at'] as String).isEmpty)) {
      throw const FormatException('Use an exact viewports entry for at.');
    }
    final keys = rule['keys'];
    final check = rule['check'];
    final summary = check == 'summaryRows';
    final sections = check == 'sectionStack';
    final count = check == 'maxWidth' || check == 'primaryAction' ? 1 : 2;
    if (keys is! List ||
        (summary || sections
            ? keys.length < (sections ? 4 : 6) ||
                  keys.length > 12 ||
                  keys.length.isOdd
            : keys.length != count) ||
        keys.toSet().length != keys.length ||
        keys.any(
          (k) =>
              k is! String ||
              k.trim() != k ||
              k.isEmpty ||
              k.length > 160 ||
              RegExp(r'[\x00-\x1f]').hasMatch(k),
        )) {
      throw FormatException(
        sections
            ? 'sectionStack needs 2–6 distinct heading and body key pairs in reading order.'
            : summary
            ? 'summaryRows needs 3–6 pairs of distinct label and value keys in row order.'
            : '$check needs $count distinct explicit widget key(s).',
      );
    }
    final dp = rule['dp'];
    if (const {'gapX', 'gapY', 'maxWidth'}.contains(check)) {
      if (dp is! num ||
          !dp.isFinite ||
          dp < 0 ||
          (check == 'maxWidth' && dp == 0)) {
        throw FormatException(
          'Supply a finite nonnegative dp for $check and a positive maximum width.',
        );
      }
    } else if (rule.containsKey('dp')) {
      throw FormatException('$check does not take dp.');
    }
  }
}

/// Validate before any navigation or resize. Only explicit project rules
/// are requirements. The Material/grid comparisons are review suggestions.
Map<String, List<Object>> parseDesignSpec(Map spec) {
  if (spec.isEmpty) {
    throw const FormatException('Supply at least one designSpec list.');
  }
  final normalized = <String, List<Object>>{};
  for (final entry in spec.entries) {
    final key = entry.key;
    final values = entry.value;
    if (key == 'composition') {
      _validateComposition(values);
      normalized['composition'] = (values as List).cast<Object>();
      continue;
    }
    if (!const {'spacing', 'fontSizes', 'radii', 'colors'}.contains(key)) {
      throw FormatException(
        'Unknown designSpec field "$key". Use spacing, fontSizes, radii, colors or composition.',
      );
    }
    if (values is! List || values.isEmpty || values.length > 128) {
      throw FormatException('designSpec.$key needs 1–128 values.');
    }
    final items = <Object>{};
    for (final item in values) {
      if (key == 'colors') {
        if (item is! String ||
            !RegExp(r'^#(?:[a-fA-F0-9]{6}|[a-fA-F0-9]{8})$').hasMatch(item)) {
          throw const FormatException(
            'Use #RRGGBB or #AARRGGBB in designSpec.colors.',
          );
        }
        items.add(
          (item.length == 7 ? '#FF${item.substring(1)}' : item).toUpperCase(),
        );
      } else if (item is num && item.isFinite && item >= 0) {
        items.add(item);
      } else {
        throw FormatException('Use nonnegative numbers in designSpec.$key.');
      }
    }
    normalized[key as String] = items.toList();
  }
  return normalized;
}

bool _validPair(Map row, int count) {
  final target = row['targetIndex'], reference = row['referenceIndex'];
  return target is int &&
      reference is int &&
      target != reference &&
      target >= 0 &&
      target < count &&
      reference >= 0 &&
      reference < count;
}

/// Missing measurements cannot establish agreement with a project rule.
String? designCoverageIssue(Map data, Map? spec, {String? viewport}) {
  if (data['unavailable'] != null) return '${data['unavailable']}';
  final design = data['design'];
  if (design is! Map) {
    return 'Design inventory unavailable. Update fp_sdk and relaunch in debug mode.';
  }
  if (design['widgets'] == 0) {
    return 'No app widgets identified. Check debug creation tracking.';
  }
  if (spec != null) {
    final checked = (design['specChecked'] as List?) ?? const [];
    final values = (design['values'] as Map?) ?? const {};
    final rules = spec['composition'];
    if (rules is List) {
      final rows = data['composition'];
      if (rows is! List || rows.length != rules.length) {
        return 'Missing composition measurements. Update fp_sdk and relaunch in debug mode.';
      }
      for (final (i, row) in rows.indexed) {
        final at = rules[i]['at'];
        if (at != null && at != viewport) continue;
        if (row is! Map ||
            row['rule'] != i + 1 ||
            row['check'] != rules[i]['check'] ||
            row['passed'] is! bool ||
            ((row['check'] == 'summaryRows' ||
                    row['check'] == 'sectionStack') &&
                row['passed'] == false &&
                !_validPair(row, (rules[i]['keys'] as List).length)) ||
            row['actual'] is! String ||
            row['expected'] is! String ||
            row['reason'] != null) {
          final reason = row is Map ? row['reason'] : null;
          return 'Composition rule ${i + 1} incomplete. ${reason ?? "No valid measurement."}';
        }
      }
    }
    final missing = spec.keys.where(
      (k) => !checked.contains(k) || (k != 'composition' && values[k] == null),
    );
    if (missing.isNotEmpty) {
      return 'No measurements verified for ${missing.join(", ")}.';
    }
  }
  return null;
}

// Compare advisory observations at the same creation site across scales.
// Reject truncated sets. Hash the exact source, widget and measured value
// locally so no additional app paths or labels enter checkpoint responses.
Map<String, List<String>> _styleSites(Map data) {
  final result = <String, List<String>>{};
  for (final (kind, rowsKey, countKey) in const [
    ('outsideScheme', 'unthemedColors', 'unthemedColorCount'),
    ('offGridSpacing', 'spacingGridIssues', 'spacingGridIssueCount'),
    ('offGridRadii', 'offGridRadii', 'offGridRadiusCount'),
  ]) {
    final rows = data[rowsKey];
    if (rows is! List ||
        rows.length > 15 ||
        data[countKey] is! int ||
        rows.length != data[countKey]) {
      continue;
    }
    final ids = <String>[];
    for (final row in rows) {
      if (row is! Map) break;
      final source = row[kind == 'offGridSpacing' ? 'source' : 'location'];
      final widget = row['widget'];
      final value = switch (kind) {
        'offGridSpacing' => row['details'],
        'offGridRadii' => row['radius'],
        _ => row['color'],
      };
      if (source is! String ||
          source.length > 160 ||
          !RegExp(r'^lib[/\\][\w./\\-]+\.dart:\d+:\d+$').hasMatch(source) ||
          widget is! String ||
          widget.isEmpty ||
          widget.length > 120 ||
          (kind == 'offGridRadii'
              ? value is! num || !value.isFinite || value <= 0
              : value is! String || value.isEmpty || value.length > 200) ||
          (kind == 'offGridSpacing' &&
              (row['count'] is! int || row['count'] < 1))) {
        break;
      }
      final bytes = utf8.encode(
        jsonEncode([kind, source, widget, value, row['count']]),
      );
      ids.add(base64Url.encode(sha256.convert(bytes).bytes.sublist(0, 12)));
    }
    if (ids.length == rows.length) result[kind] = ids;
  }
  return result;
}

/// Never infer a successful condition from a clean audit. An older SDK may
/// have ignored the request, or the IME may have closed during capture.
Map<String, dynamic>? reviewMeasurement(Map data, String name) {
  final proof = data['condition'];
  final view = data['window']?.toString().split(' ').first;
  if (proof is! Map ||
      proof['name'] != name ||
      proof['verified'] != true ||
      proof['restored'] != true ||
      view == null ||
      !RegExp(r'^\d+x\d+$').hasMatch(view)) {
    return null;
  }
  final scale = proof['scale'],
      inset = proof['inset'],
      device = proof['deviceInset'];
  if (scale is! num ||
      !scale.isFinite ||
      scale <= 0 ||
      inset is! num ||
      !inset.isFinite ||
      inset < 0 ||
      device is! num ||
      !device.isFinite ||
      device < 0) {
    return null;
  }
  final valid = switch (name) {
    'current' => true,
    'keyboardOpen' => device > 0 && (inset - device).abs() <= 0.5,
    'simulatedKeyboard' => device == 0 && inset > 0,
    'largeText' => scale == 2,
    _ => false,
  };
  if (!valid) return null;
  final sites =
      data['anchorVisible'] == true &&
          inset == 0 &&
          device == 0 &&
          (name == 'current' || name == 'largeText')
      ? _styleSites(data)
      : const {};
  return {
    if (sites.isNotEmpty) 'styleSites': sites,
    'name': name,
    'viewport': view,
    'scale': scale,
    'inset': inset,
    'deviceInset': device,
    if (data['anchorVisible'] is bool) 'anchorVisible': data['anchorVisible'],
    if (data['grid'] case {'visible': int visible, 'total': int total}
        when data['anchorVisible'] == true &&
            total >= 2 &&
            visible >= 0 &&
            visible <= total &&
            visible <= 128)
      'grid': {'visible': visible, 'total': total},
  };
}

/// Preserve original rule numbers across layouts. A desktop-only control
/// can legitimately be missing on a phone.
Iterable<Map> compositionRows(Map data, Map? spec, String? viewport) sync* {
  final rules = spec?['composition'];
  final rows = data['composition'];
  if (rules is! List || rows is! List) return;
  for (final (i, rule) in rules.indexed) {
    if (rule['at'] != null && rule['at'] != viewport) continue;
    if (i < rows.length && rows[i] is Map) yield rows[i] as Map;
  }
}

/// Restrict profile payloads to a closed set of measurements. In particular,
/// never forward an app's widget text, keys, data or host paths to a builder.
Map<String, dynamic>? conventionSample(Map data) {
  final sample = data['conventions'];
  final viewport = data['window']?.toString().split(' ').first;
  if (sample is! Map ||
      sample['truncated'] is! bool ||
      viewport == null ||
      !RegExp(r'^\d+x\d+$').hasMatch(viewport)) {
    return null;
  }
  final rows = sample['rows'];
  if (rows is! List || rows.length > 48) return null;
  final result = <Map<String, dynamic>>[];
  for (final row in rows) {
    if (row is! Map) return null;
    final role = row['role'];
    final value = row['value'];
    final property = row['property'];
    final count = row['count'];
    final source = row['source'];
    if (role is! String ||
        role.length > 160 ||
        !RegExp(
          r'^[\w$/]+ \((light|dark) (ltr|rtl) [\d.]+\)$',
        ).hasMatch(role) ||
        !const {
          'padding',
          'margin',
          'gap',
          'spacing',
          'runSpacing',
          'type',
          'radius',
          'color',
          'fill',
        }.contains(property) ||
        value is! String ||
        value.length > 96 ||
        !RegExp(
          r'^(#[0-9A-F]{8}|\[[\d.,-]+\]|[\d.]+(dp|sp/\d+))$',
        ).hasMatch(value) ||
        count is! int ||
        count < 1) {
      return null;
    }
    result.add({
      'role': role,
      'property': property,
      'value': value,
      'count': count,
      if (source is String &&
          source.length <= 200 &&
          RegExp(r'^lib/[\w./-]+\.dart:\d+:\d+$').hasMatch(source))
        'source': source,
    });
  }
  return {
    'viewport': viewport,
    'rows': result,
    'truncated': sample['truncated'],
    if (sample['omitted'] is int && sample['omitted'] > 0)
      'omitted': sample['omitted'],
  };
}

/// Text-only MCP clients need the same signal without the full inventory.
String conventionSummary(Map sample) {
  if (sample['truncated'] == true) {
    return 'Incomplete style sample. No reliable convention inferred.';
  }
  final groups = <(String, String), List<Map>>{};
  for (final row in sample['rows'] as List) {
    (groups[(row['role'] as String, row['property'] as String)] ??= []).add(
      row,
    );
  }
  final patterns = groups.values.where(
    (rows) => rows.length == 1 && rows.first['count'] >= 3,
  );
  final lines = <String>[
    if (patterns.isEmpty)
      'No consistent group of three peers in the sample.'
    else
      'Repeated styles (check the component state before reuse)',
    for (final group in patterns.take(5))
      '- ${group.single['role'].split(' (').first} ${group.single['property']} ${group.single['value']} ×${group.single['count']} ${group.single['source'] ?? ''}'
          .trimRight(),
    if (sample['omitted'] != null)
      '${sample['omitted']} other style groups omitted.',
  ];
  return lines.join('\n');
}

String designInventory(Map data) {
  final design = data['design'];
  final out = <String>[];
  if (design is Map) {
    final scheme = design['scheme'];
    if (scheme is Map) {
      out.add(
        'ColorScheme  ${scheme.entries.map((e) => '${e.key} ${e.value}').join(' · ')}',
      );
    }
    final values = design['values'] as Map? ?? const {};
    for (final entry in const {
      'spacing': 'Spacing dp',
      'fontSizes': 'Type sp/weight',
      'radii': 'Radii dp',
      'colors': 'Explicit colors',
    }.entries) {
      final counts = values[entry.key] as Map?;
      if (counts == null || counts.isEmpty) continue;
      final total = (design['distinct']?[entry.key] as int?) ?? counts.length;
      final items = counts.entries.map(
        (e) => '${e.key}${e.value == 1 ? '' : '×${e.value}'}',
      );
      out.add(
        '${entry.value}  ${items.join(', ')}${total > counts.length ? ' (+${total - counts.length} more)' : ''}',
      );
    }
  }
  final frames = data['frames'];
  if (frames is Map) {
    final count = frames['sampleCount'] ?? 0;
    final build = data['build'] == 'profile' ? 'profile' : 'debug estimate';
    out.add(
      frames['note'] != null || count == 0
          ? 'Frames unavailable. ${frames['note'] ?? 'No samples yet.'}'
          : 'Recent frames ($build, rolling)  ${frames['jankCount']}/$count over ${frames['frameBudgetMs']}ms · p90 ${frames['p90FrameMs']}ms · mean build/raster ${frames['avgBuildDurationMs']}/${frames['avgRasterDurationMs']}ms',
    );
  }
  return out.join('\n');
}
