import 'feature_probe.dart';
import 'feature_store.dart';

part 'project_design.dart';

typedef _Json = Map<String, dynamic>;
typedef _Key = ({String viewport, String role, String property});

const _advice = {
  'padding': 'Reuse the reference padding in left, top, right, bottom order.',
  'margin': 'Check the reference margin and directional insets.',
  'type': 'Reuse the reference text role and compare font size and weight.',
  'radius': 'Reuse the component shape and corner radius.',
  'gap': 'Match the spacer between equivalent controls.',
  'spacing': 'Check the spacing of the reference Row, Column or Wrap.',
  'runSpacing': 'Match the vertical or horizontal space between runs.',
  'fill': 'Check the surface role and control state before changing the fill.',
  'color': 'Check the theme and control state before changing the foreground.',
};

bool _color(String property) => property == 'fill' || property == 'color';

String _category(String property) => switch (property) {
  'type' => 'fontSizes',
  'color' || 'fill' => 'colors',
  'radius' => 'radii',
  _ => 'spacing',
};

class _Snapshot {
  final groups = <_Key, List<_Json>>{};
  final views = <String>{};
  bool complete = true;
  int omitted = 0;

  _Snapshot(Object? samples) {
    if (samples is! List || samples.isEmpty || samples.length > 4) {
      complete = false;
      return;
    }
    for (final frame in samples) {
      if (frame is! Map ||
          frame['viewport'] is! String ||
          !RegExp(r'^\d{2,5}x\d{2,5}$').hasMatch(frame['viewport']) ||
          !views.add(frame['viewport']) ||
          frame['truncated'] != false ||
          frame['rows'] is! List ||
          frame['rows'].length > 48) {
        complete = false;
        continue;
      }
      if (frame['omitted'] case final int count) omitted += count;
      for (final row in frame['rows']) {
        if (row is! Map ||
            row['role'] is! String ||
            row['role'].length > 160 ||
            row['value'] is! String ||
            row['value'].length > 96 ||
            row['count'] is! int ||
            row['count'] < 1 ||
            !_advice.containsKey(row['property'])) {
          complete = false;
          continue;
        }
        final key = (
          viewport: frame['viewport'] as String,
          role: row['role'] as String,
          property: row['property'] as String,
        );
        (groups[key] ??= []).add({
          'value': row['value'],
          'count': row['count'],
          if (row['source'] is String && row['source'].length <= 200)
            'source': row['source'],
        });
      }
    }
  }
}

/// Frozen for the duration of one run, including repairs and readback.
/// Treat a repeated value as a local convention only when all visible
/// instances of the same contextual role agree. Explicit specs take priority.
class LearnedDesign {
  final bool enforce;
  final _rules = <_Key, _Json>{};
  String? unavailable;
  int _omitted = 0;

  LearnedDesign(
    Object? samples, {
    required this.enforce,
    required int viewCount,
    Map? spec,
  }) {
    final baseline = _Snapshot(samples);
    _omitted = baseline.omitted;
    if (!baseline.complete || baseline.views.length != viewCount) {
      unavailable =
          'Incomplete style samples. Check debug tracking, viewport coverage and the 48-value limit.';
      return;
    }
    for (final MapEntry(:key, :value) in baseline.groups.entries) {
      if (value.length != 1 || value.single['count'] < 3) continue;
      final category = _category(key.property);
      if (spec?.containsKey(category) == true) continue;
      _rules[key] = value.single;
    }
    if (baseline.views.any(
      (view) => !_rules.keys.any(
        (key) => key.viewport == view && (!enforce || !_color(key.property)),
      ),
    )) {
      unavailable =
          'Need three consistent visible peers per viewport. Choose a representative screen or use explicit design rules.';
    }
  }

  // All learned properties, even when only the top eight examples fit
  // in the agent request. Colors are always advisory.
  List<String> get enforcedProperties => ({
    for (final key in _rules.keys)
      if (enforce && !_color(key.property)) key.property,
  }.toList()..sort());

  _Json get summary {
    final entries = _rules.entries.toList()
      ..sort((a, b) => (b.value['count'] as int).compareTo(a.value['count']));
    return {
      'mode': enforce ? 'enforce' : 'suggest',
      'unavailable': ?unavailable,
      'learned': _rules.length,
      if (_omitted > 0) 'omitted': _omitted,
      'patterns': [
        for (final entry in entries.take(8))
          {
            'viewport': entry.key.viewport,
            'role': entry.key.role,
            'property': entry.key.property,
            ...entry.value,
          },
      ],
    };
  }

  /// Return a correction candidate only when this comparison alone failed
  /// a complete run and the entire group changed at the same creation site.
  _Json? compare(_Json evidence) {
    final clean = evidence['passed'] == true && evidence['incomplete'] == false;
    final current = evidence['visual'];
    if (current is! Map) {
      if (enforce) {
        evidence['passed'] = false;
        evidence['incomplete'] = true;
        evidence['reason'] =
            'No visual measurements for learned design checks.';
      }
      return null;
    }
    final review = <String, dynamic>{...current};
    evidence['visual'] = review;
    final observed = _Snapshot(review.remove('samples'));
    final findings = <dynamic>[...?review['findings'] as List?];
    final issues = <_Json>[];
    var compared = 0;
    var missing = 0;
    for (final MapEntry(:key, :value) in _rules.entries) {
      final rows = observed.groups[key];
      final blocking = enforce && !_color(key.property);
      if (rows == null) {
        if (blocking) missing++;
        continue;
      }
      compared++;
      final differences = rows.where((row) => row['value'] != value['value']);
      if (differences.isEmpty) continue;
      final actual = differences.first;
      issues.add({
        'kind': 'styleDrift',
        'severity': blocking ? 'error' : 'advisory',
        'viewport': key.viewport,
        'role': key.role,
        'property': key.property,
        'actual': actual['value'],
        'expected': value['value'],
        'peers': value['count'],
        'affected': actual['count'],
        'location': ?actual['source'],
        'referenceLocation': ?value['source'],
        'advice': _advice[key.property],
      });
    }
    final incomplete = unavailable != null || !observed.complete || missing > 0;
    review['learning'] = {
      'learned': _rules.length,
      'compared': compared,
      'differences': issues.length,
      if (observed.omitted > 0) 'omitted': observed.omitted,
      if (incomplete) 'incomplete': true,
      if (missing > 0) 'missing': missing,
    };
    if (enforce && incomplete) {
      evidence['reason'] =
          unavailable ??
          'Learned styles could not be remeasured. Check the original components, viewport, theme and text scale.';
      evidence['incomplete'] = true;
      review['incomplete'] = true;
      issues.insert(0, {
        'kind': 'styleCoverage',
        'severity': 'incomplete',
        'advice': evidence['reason'],
      });
    }
    if (issues.any((e) => e['severity'] != 'advisory')) {
      review['passed'] = false;
      evidence['passed'] = false;
    }
    review['findings'] = [
      ...issues.where((e) => e['severity'] != 'advisory').take(8),
      ...issues.where((e) => e['severity'] == 'advisory').take(4),
      ...findings,
    ];
    if (!enforce ||
        !clean ||
        incomplete ||
        current['passed'] != true ||
        current['incomplete'] != false ||
        _omitted != 0 ||
        observed.omitted != 0 ||
        compared != _rules.length ||
        issues.length != 1)
      return null;
    final drift = issues.single;
    if (observed.groups[_driftKey(drift)]?.length != 1 ||
        drift['severity'] != 'error' ||
        drift['location'] is! String ||
        drift['location'] != drift['referenceLocation'] ||
        drift['affected'] != drift['peers'])
      return null;
    return drift;
  }

  _Key _driftKey(_Json drift) => (
    viewport: drift['viewport'] as String,
    role: drift['role'] as String,
    property: drift['property'] as String,
  );

  bool restored(Object? samples, _Json drift) {
    final snapshot = _Snapshot(samples);
    final rows = snapshot.groups[_driftKey(drift)];
    return snapshot.complete &&
        snapshot.omitted == 0 &&
        rows != null &&
        rows.length == 1 &&
        rows.single['value'] == drift['expected'] &&
        rows.single['source'] == drift['location'] &&
        rows.single['count'] == drift['peers'];
  }
}
