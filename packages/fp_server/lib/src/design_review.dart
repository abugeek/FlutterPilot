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
    if (!const {'spacing', 'fontSizes', 'radii', 'colors'}.contains(key)) {
      throw FormatException(
        'Unknown designSpec field "$key". Use spacing, fontSizes, radii or colors.',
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

/// Missing measurements cannot establish agreement with a project rule.
String? designCoverageIssue(Map data, Map? spec) {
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
    final missing = spec.keys.where(
      (k) => !checked.contains(k) || values[k] == null,
    );
    if (missing.isNotEmpty) {
      return 'No measurements verified for ${missing.join(", ")}.';
    }
  }
  return null;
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
