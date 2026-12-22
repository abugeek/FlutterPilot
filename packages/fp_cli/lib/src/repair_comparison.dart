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
  Map<String, DesignFit> _bestFits = {};
  bool _confirmStyles = false;

  // A tie requires the same coverage per device. A missing role, fewer
  // measured sessions or a new mismatch on any device cannot win it.
  bool _preserves(Map<String, DesignFit> next, Map<String, DesignFit> prior) =>
      next.length == baseline.length &&
      prior.length == baseline.length &&
      prior.entries.every((e) => next[e.key]?.preserves(e.value) == true);

  static int _differences(Map<String, DesignFit> fits) =>
      fits.values.fold(0, (sum, fit) => sum + fit.differences);

  static bool _sameGrids(
    Map<String, _RepairSample> next,
    Map<String, _RepairSample> prior,
  ) => next.entries.every((e) {
    final a = e.value.grids;
    final b = prior[e.key]?.grids;
    return b != null &&
        a.length == b.length &&
        a.entries.every((cell) => b[cell.key] == cell.value);
  });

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
    required Map<String, DesignFit> fits,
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
    final repeated = <String, int>{};
    String? reason;
    for (final entry in reference.entries) {
      final name = entry.key;
      final target = targets[name];
      final sample = target == null ? null : _RepairSample.read(plan, target);
      final failed = target == null ? <String>{} : _blockers(target);
      blockers.addAll(failed);
      if (sample != null) samples[name] = sample;
      final observed = <String, int>{};
      final regression = target?['passed'] == false
          ? 'Required checks failed.'
          : sample == null
          ? 'Missing checkpoint evidence.'
          : sample.regression(entry.value, confirm ? null : observed) ??
                (confirm ? sample.regression(baseline[name]!, observed) : null);
      for (final entry in observed.entries) {
        repeated.update(
          entry.key,
          (n) => n + entry.value,
          ifAbsent: () => entry.value,
        );
      }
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
    if (repeated.isNotEmpty) row['alreadyVisibleAtCurrentScale'] = repeated;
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
    if (fits.length == baseline.length) {
      row['designFit'] = {
        'compared': fits.values.fold<int>(0, (sum, fit) => sum + fit.compared),
        'differences': _differences(fits),
      };
    }
    if (confirm &&
        _confirmStyles &&
        (!_preserves(fits, _bestFits) || !_sameGrids(samples, best!))) {
      reason ??=
          'Could not confirm the project styles used to choose this repair.';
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
      final gridWins =
          best != null &&
          _total(samples) == _total(best!) &&
          prior != null &&
          retained != null &&
          _keepsEveryGrid(retained, prior) &&
          _sum(retained) > _sum(prior);
      final tied =
          best != null &&
          _total(samples) == _total(best!) &&
          (retained != null || baseline.values.every((v) => v.grids.isEmpty)) &&
          _sameGrids(samples, best!);
      final styleWins =
          tied &&
          _preserves(fits, _bestFits) &&
          _differences(fits) < _differences(_bestFits);
      if (best == null ||
          _total(samples) < _total(best!) ||
          gridWins ||
          styleWins) {
        if (gridWins) row['tieBreak'] = 'retainedGridCells';
        if (styleWins) row['tieBreak'] = 'designFit';
        _confirmStyles = styleWins;
        _bestFits = Map.of(fits);
        best = samples;
        bestEdits = edits;
        bestIndex = index;
        _bestRetention = retained;
      } else if (tied &&
          _preserves(_bestFits, fits) &&
          _differences(_bestFits) < _differences(fits)) {
        _confirmStyles = true;
        row['keptPriorFor'] = 'designFit';
      }
    }
    return true;
  }
}

class _RepairSample {
  _RepairSample(this.layouts, this.counts, this.grids, this.shared);
  final Map<(String, String), String> shared;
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
    final shared = <(String, String), String>{};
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
        final sites = state['sharedStyles'];
        if (name == 'largeText' &&
            sites is Map &&
            states.first['name'] == 'current' &&
            (state['measurements'] as List).length == 1 &&
            [states.first, state].every((s) {
              final m = (s['measurements'] as List).single;
              return m['deviceInset'] == 0 &&
                  m['inset'] == 0 &&
                  m['viewport'] == state['measurements'][0]['viewport'];
            }) &&
            states.first['measurements'][0]['scale'] < 2) {
          for (final kind in [
            'offGridSpacing',
            'offGridRadii',
            'outsideScheme',
          ]) {
            final proof = sites[kind];
            final n = counts[(phase, 'current', kind)];
            if (proof is String &&
                RegExp(r'^[a-zA-Z0-9_-]{16}$').hasMatch(proof) &&
                n != null &&
                n > 0 &&
                n <= 15 &&
                (issues[kind] ?? 0) is int &&
                (issues[kind] ?? 0) <= n) {
              shared[(phase, kind)] = proof;
            }
          }
        }
        for (final MapEntry(:key, :value) in issues.entries) {
          if (key is! String || value is! int || value < 0) return null;
          // A space-saving suggestion is an experiment, never a reason to
          // reject a fix that needed more room for a caption.
          if (key == 'gridSpace') continue;
          counts[(phase, name, key)] = value;
        }
      }
    }
    return _RepairSample(jsonEncode(layouts), counts, grids, shared);
  }

  String? regression(_RepairSample prior, Map<String, int>? repeated) {
    if (layouts != prior.layouts)
      return 'Changed viewport, scale or keyboard evidence.';
    for (final MapEntry(:key, :value) in counts.entries) {
      final before = prior.counts[key] ?? 0;
      if (value > before) {
        final (phase, state, kind) = key;
        // Allow only an existing advisory reappearing at large text.
        // It still counts in ranking. Confirmation cannot add new issues.
        final proof = shared[(phase, kind)];
        if (repeated != null &&
            state == 'largeText' &&
            proof != null &&
            prior.shared[(phase, kind)] == proof &&
            counts[(phase, 'current', kind)] ==
                prior.counts[(phase, 'current', kind)]) {
          repeated.update(
            kind,
            (n) => n + value - before,
            ifAbsent: () => value - before,
          );
          continue;
        }
        return '$phase ($state) increased $kind from $before to $value.';
      }
    }
    return null;
  }
}
