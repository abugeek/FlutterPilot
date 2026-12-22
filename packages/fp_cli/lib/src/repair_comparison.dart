part of 'feature_workflow.dart';

// Single-session reports keep their original shape. Fleet names come from
// the caller's explicit session list and never from the app or a proposal.
Map<String, FeatureJson> _targetEvidence(FeatureJson evidence) =>
    evidence['targets'] == null
    ? {'': evidence}
    : (evidence['targets'] as Map).cast<String, FeatureJson>();

/// Compare measured layouts, never screenshots, code size or model scores.
/// Edits stay in memory. A selected patch is reapplied to the original
/// source and must pass a fresh verification before it can be kept.
class _RepairComparison {
  _RepairComparison(this.plan);
  final FeaturePlan plan;
  final candidates = <FeatureJson>[];
  final summary = <String, dynamic>{};
  final baseline = <String, _RepairSample>{};
  Map<String, _RepairSample>? best;
  List? bestEdits;
  int? bestIndex;
  List<int>? _bestRetention;

  // Compare the same grid at the same layout index on each device. A
  // smaller viewport may need fewer cells to remain legible. Never reward
  // fitting more cells than the baseline, or offset a loss on another screen.
  List<int>? _retention(Map<String, _RepairSample> samples) {
    final retained = <int>[];
    for (final MapEntry(:key, :value) in baseline.entries) {
      final current = samples[key];
      if (current == null || current.layouts != value.layouts) return null;
      for (final cell in value.grids.entries) {
        final actual = current.grids[cell.key];
        final original = cell.value;
        if (actual == null || actual.total != original.total) return null;
        retained.add(actual.visible.clamp(0, original.visible));
      }
    }
    return retained.isEmpty ? null : retained;
  }

  static bool _keepsEveryGrid(List<int>? current, List<int> previous) =>
      current != null &&
      current.length == previous.length &&
      previous.indexed.every((row) => current[row.$1] >= row.$2);

  static int _sum(List<int> cells) => cells.fold(0, (a, b) => a + b);

  static int _total(Map<String, _RepairSample> samples) =>
      samples.values.fold(0, (n, sample) => n + sample.total);

  void start(FeatureJson evidence) {
    final targets = _targetEvidence(evidence);
    for (final MapEntry(:key, :value) in targets.entries) {
      final sample = _RepairSample.read(plan, value);
      if (sample == null) {
        throw StateError(
          '${key.isEmpty ? "" : "$key: "}Comparison needs passing assertions and complete checkpoint coverage. Check the session worker.',
        );
      }
      baseline[key] = sample;
    }
    if (!targets.values.any((e) => e['visual']?['passed'] == false)) {
      throw StateError(
        'Compare repairs on a measured visual failure with passing assertions.',
      );
    }
    final original = _retention(baseline);
    summary.addAll({
      'baselineIssues': _total(baseline),
      if (original != null) 'baselineGridCells': _sum(original),
      if (evidence.containsKey('targets'))
        'baselineBySession': {
          for (final entry in baseline.entries) entry.key: entry.value.total,
        },
      'candidates': candidates,
    });
  }

  static Set<String> _blockers(FeatureJson evidence) => {
    if (evidence['cases']?['passed'] == false) 'assertion',
    if (evidence['errors'] case final List errors when errors.isNotEmpty)
      'runtime',
    for (final finding in evidence['visual']?['findings'] as List? ?? const [])
      if (finding is Map &&
          finding['severity'] == 'error' &&
          finding['kind'] is String)
        finding['kind'],
  };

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
    final targets = _targetEvidence(evidence);
    final reference = confirm ? best! : baseline;
    final samples = <String, _RepairSample>{};
    final details = <String, FeatureJson>{};
    final blockers = <String>{};
    String? reason;
    for (final entry in reference.entries) {
      final name = entry.key;
      final target = targets[name];
      final sample = target == null ? null : _RepairSample.read(plan, target);
      final failed = target == null ? <String>{} : _blockers(target);
      blockers.addAll(failed);
      if (sample != null) samples[name] = sample;
      final regression = target?['passed'] == false
          ? 'Required checks failed.'
          : sample == null
          ? 'Missing checkpoint evidence.'
          : sample.regression(entry.value);
      if (regression != null)
        reason ??= name.isEmpty ? regression : '$name: $regression';
      details[name] = {
        'issues': ?sample?.total,
        if (failed.isNotEmpty) 'blocking': failed.take(5).toList(),
        'reason': ?regression,
      };
    }
    if (targets.length != reference.length) reason ??= 'Session set changed.';
    if (samples.length == reference.length) row['issues'] = _total(samples);
    if (evidence.containsKey('targets')) row['targets'] = details;
    if (attempt['quality']?['passed'] == false) blockers.add('quality');
    for (final entry in (attempt['reviews'] as Map).entries) {
      if (entry.value['passed'] != true) blockers.add(entry.key);
    }
    if (blockers.isNotEmpty) row['blocking'] = blockers.take(5).toList();
    if (attempt['passed'] != true) reason ??= 'Required checks failed.';
    final retained = _retention(samples);
    if (retained != null) row['retainedGridCells'] = _sum(retained);
    if (confirm &&
        _bestRetention != null &&
        !_keepsEveryGrid(retained, _bestRetention!)) {
      reason ??=
          'Could not confirm the visible grid capacity of the selected repair.';
    }
    if (reason != null) {
      row['reason'] = reason;
      row['eligible'] = false;
      return false;
    }
    row['eligible'] = true;
    if (confirm) {
      summary['selected'] = bestIndex;
    } else {
      final prior = _bestRetention;
      final tieBreak =
          best != null &&
          _total(samples) == _total(best!) &&
          prior != null &&
          retained != null &&
          _keepsEveryGrid(retained, prior) &&
          _sum(retained) > _sum(prior);
      if (best == null || _total(samples) < _total(best!) || tieBreak) {
        if (tieBreak) row['tieBreak'] = 'retainedGridCells';
        best = samples;
        bestEdits = edits;
        bestIndex = index;
        _bestRetention = retained;
      }
    }
    return true;
  }
}

class _RepairSample {
  _RepairSample(this.layouts, this.counts, this.grids);
  final Map<int, ({int visible, int total})> grids;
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
    final grids = <int, ({int visible, int total})>{};
    final counts = <(String, String, String), int>{};
    for (final (i, phase) in plan.checkpoints.keys.indexed) {
      final screen = screens[i];
      if (screen is! Map ||
          screen['phase'] != phase ||
          screen['incomplete'] != false)
        return null;
      final states = screen['states'];
      if (states is! List ||
          !hasCheckpointCoverage(plan.checkpointSpec(phase), states)) {
        return null;
      }
      for (final state in states) {
        if (state is! Map ||
            state['restored'] != true ||
            state['incomplete'] != false)
          return null;
        final name = state['name'] as String;
        final issues = state['issues'];
        if (issues is! Map) return null;
        for (final m in state['measurements'] as List) {
          if (m['grid'] case {'visible': int visible, 'total': int total}
              when total >= 2 &&
                  visible >= 0 &&
                  visible <= total &&
                  visible <= 128) {
            grids[layouts.length] = (visible: visible, total: total);
          }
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
    return _RepairSample(jsonEncode(layouts), counts, grids);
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
