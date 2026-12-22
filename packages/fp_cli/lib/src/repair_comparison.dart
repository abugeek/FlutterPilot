part of 'feature_workflow.dart';

/// Compare measured layouts, never screenshots, code size or model scores.
/// Edits stay in memory. A selected patch is reapplied to the original
/// source and must pass a fresh verification before it can be kept.
class _RepairComparison {
  _RepairComparison(this.plan);
  final FeaturePlan plan;
  final candidates = <FeatureJson>[];
  final summary = <String, dynamic>{};
  late _RepairSample baseline;
  _RepairSample? best;
  List? bestEdits;
  int? bestIndex;

  void start(FeatureJson evidence) {
    final sample = _RepairSample.read(plan, evidence);
    if (sample == null || evidence['visual']?['passed'] != false) {
      throw StateError(
        'Compare repairs on a measured visual failure with passing assertions. Check checkpoint coverage and update the session worker.',
      );
    }
    baseline = sample;
    summary.addAll({'baselineIssues': sample.total, 'candidates': candidates});
  }

  bool consider(
    int index,
    FeatureJson attempt,
    List edits, {
    required bool confirm,
  }) {
    final row = <String, dynamic>{'candidate': confirm ? bestIndex : index};
    if (confirm) {
      summary['confirmation'] = row;
    } else {
      candidates.add(row);
    }
    final evidence = attempt['evidence'] as FeatureJson;
    final sample = _RepairSample.read(plan, evidence);
    if (sample != null) row['issues'] = sample.total;
    final blockers = <String>{
      if (evidence['cases']?['passed'] == false) 'assertion',
      if (evidence['errors'] case final List errors when errors.isNotEmpty)
        'runtime',
      for (final finding
          in evidence['visual']?['findings'] as List? ?? const [])
        if (finding is Map &&
            finding['severity'] == 'error' &&
            finding['kind'] is String)
          finding['kind'],
      if (attempt['quality']?['passed'] == false) 'quality',
      for (final entry in (attempt['reviews'] as Map).entries)
        if (entry.value['passed'] != true) entry.key,
    };
    if (blockers.isNotEmpty) row['blocking'] = blockers.take(5).toList();
    final reference = confirm ? best! : baseline;
    final reason = attempt['passed'] != true
        ? 'Required checks failed.'
        : sample == null
        ? 'Missing checkpoint evidence.'
        : sample.regression(reference);
    if (reason != null || sample == null) {
      row['reason'] = reason;
      row['eligible'] = false;
      return false;
    }
    row['eligible'] = true;
    if (confirm) {
      summary['selected'] = bestIndex;
    } else if (best == null || sample.total < best!.total) {
      best = sample;
      bestEdits = edits;
      bestIndex = index;
    }
    return true;
  }
}

class _RepairSample {
  _RepairSample(this.layouts, this.counts);
  final String layouts;
  final Map<(String, String, String), int> counts;
  int get total => counts.values.fold(0, (sum, count) => sum + count);

  static _RepairSample? read(FeaturePlan plan, FeatureJson evidence) {
    final visual = evidence['visual'];
    if (evidence['incomplete'] != false ||
        evidence['cases']?['passed'] != true ||
        visual is! Map ||
        visual['incomplete'] != false)
      return null;
    final screens = visual['checkpoints'];
    if (screens is! List || screens.length != plan.checkpoints.length)
      return null;
    final layouts = <Object>[];
    final counts = <(String, String, String), int>{};
    for (final (i, phase) in plan.checkpoints.keys.indexed) {
      final screen = screens[i];
      if (screen is! Map ||
          screen['phase'] != phase ||
          screen['incomplete'] != false)
        return null;
      final states = screen['states'];
      if (states is! List || states.isEmpty) return null;
      for (final state in states) {
        if (state is! Map ||
            state['restored'] != true ||
            state['incomplete'] != false)
          return null;
        final name = state['name'],
            samples = state['measurements'],
            issues = state['issues'];
        if (name is! String ||
            samples is! List ||
            samples.isEmpty ||
            issues is! Map)
          return null;
        for (final m in samples) {
          if (m is! Map ||
              m['anchorVisible'] != true ||
              m['name'] != name ||
              m['viewport'] is! String ||
              m['scale'] is! num ||
              m['inset'] is! num ||
              m['deviceInset'] is! num)
            return null;
          layouts.add([
            phase,
            name,
            m['viewport'],
            m['scale'],
            m['inset'],
            m['deviceInset'],
          ]);
        }
        for (final MapEntry(:key, :value) in issues.entries) {
          if (key is! String || value is! int || value < 0) return null;
          counts[(phase, name, key)] = value;
        }
      }
    }
    return _RepairSample(jsonEncode(layouts), counts);
  }

  String? regression(_RepairSample prior) {
    if (layouts != prior.layouts)
      return 'Changed viewport, scale or keyboard evidence.';
    for (final MapEntry(:key, :value) in counts.entries) {
      final before = prior.counts[key] ?? 0;
      if (value > before) {
        final (phase, state, kind) = key;
        return '$phase ($state) increased $kind from $before to $value.';
      }
    }
    return null;
  }
}
