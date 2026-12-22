part of 'visual_review.dart';

// keyboardOpen verifies the current frame, it doesn't synthesize a focus
// action or replay the case. The other two conditions are independent.
List<String> _stateOrder(List states) => [
  if (states.contains('keyboardOpen')) 'keyboardOpen' else 'current',
  for (final state in states)
    if (state != 'keyboardOpen') state as String,
];

void _validateStates(_Json spec) {
  final states = spec['states'];
  if (states is! List ||
      states.isEmpty ||
      states.length > 2 ||
      states.toSet().length != states.length ||
      !states.every(
        const {'keyboardOpen', 'simulatedKeyboard', 'largeText'}.contains,
      ) ||
      (states.contains('keyboardOpen') &&
          (states.contains('simulatedKeyboard') ||
              spec.containsKey('viewports')))) {
    throw const FormatException(
      'Use distinct largeText and/or simulatedKeyboard states, or keyboardOpen on a real device without resizing or simulating.',
    );
  }
  final count =
      _stateOrder(states).length * ((spec['viewports'] as List?)?.length ?? 1);
  if (count > 4) {
    throw const FormatException(
      'Limit the review to four state and viewport combinations including the starting state.',
    );
  }
}

List<_Json>? _verifiedStates(
  Object? data,
  String name,
  List? views, {
  required bool anchored,
}) {
  if (data is! List || data.isEmpty) return null;
  final expected = views?.length ?? 1;
  // An anchor failure stops the matrix early. Retain its measured prefix
  // for diagnosis, never as complete coverage. Only map previews when the
  // sample order and count are both known.
  if (data.length != expected &&
      !(anchored &&
          data.length < expected &&
          data.last is Map &&
          data.last['anchorVisible'] == false))
    return null;
  final rows = <_Json>[];
  for (final (i, row) in data.indexed) {
    if (row is! Map || row['name'] != name) return null;
    final view = row['viewport'];
    final scale = row['scale'],
        inset = row['inset'],
        device = row['deviceInset'];
    if (view is! String ||
        !_dimensions.hasMatch(view) ||
        (views != null && (_presets[views[i]] ?? views[i]) != view) ||
        scale is! num ||
        !scale.isFinite ||
        scale <= 0 ||
        inset is! num ||
        !inset.isFinite ||
        inset < 0 ||
        device is! num ||
        !device.isFinite ||
        device < 0 ||
        (name == 'largeText' && scale != 2) ||
        (name == 'keyboardOpen' &&
            (device <= 0 || (device - inset).abs() > .5)) ||
        (name == 'simulatedKeyboard' && (device != 0 || inset == 0))) {
      return null;
    }
    rows.add({
      'name': name,
      'viewport': view,
      'scale': scale,
      'inset': inset,
      'deviceInset': device,
      if (row['anchorVisible'] is bool) 'anchorVisible': row['anchorVisible'],
      if (row['grid'] case {'visible': int visible, 'total': int total}
          when anchored &&
              row['anchorVisible'] == true &&
              total >= 2 &&
              visible >= 0 &&
              visible <= total &&
              visible <= 128)
        'grid': {'visible': visible, 'total': total},
    });
  }
  return rows;
}

/// Check a worker's complete checkpoint against the caller's plan. An
/// older worker might omit the same requested state on every attempt.
bool hasCheckpointCoverage(_Json spec, List states) {
  final order = _stateOrder(spec['states'] as List? ?? const []);
  if (states.length != order.length) return false;
  for (final (i, name) in order.indexed) {
    final state = states[i];
    if (state is! Map || state['name'] != name) return false;
    final rows = _verifiedStates(
      state['measurements'],
      name,
      spec['viewports'] as List?,
      anchored: true,
    );
    if (rows == null || rows.any((m) => m['anchorVisible'] != true)) {
      return false;
    }
  }
  return true;
}

// On a single anchored layout, a repair may make a pre-existing
// token visible at 2×. Require the complete large-text multiset to be
// contained in the current one. Preserve only a compact fingerprint of
// the latter for comparisons across attempts. Never send raw sites.
Map<String, String>? _sharedStyles(_Review baseline, _Review large) {
  if (baseline.styleSites == null || large.styleSites == null) return null;
  final proof = <String, String>{};
  for (final kind in ['offGridSpacing', 'offGridRadii', 'outsideScheme']) {
    List<String>? sites(_Review review) {
      final rows = review.styleSites?[kind];
      if (rows is! List ||
          rows.length > 15 ||
          rows.length != (review.issues?[kind] ?? 0) ||
          rows.any(
            (id) =>
                id is! String || !RegExp(r'^[a-zA-Z0-9_-]{16}$').hasMatch(id),
          )) {
        return null;
      }
      return List<String>.from(rows)..sort();
    }

    final a = sites(baseline), b = sites(large);
    if (a == null || a.isEmpty || b == null) continue;
    final available = [...a];
    if (!b.every(available.remove)) continue;
    proof[kind] = base64Url.encode(
      sha256.convert(utf8.encode(a.join())).bytes.sublist(0, 12),
    );
  }
  return proof.isEmpty ? null : proof;
}

Future<_Json> _reviewStates(
  _Json spec,
  _Call call,
  bool learn, {
  String? anchor,
}) async {
  final order = _stateOrder(spec['states'] as List? ?? const []);
  final effective = {'preview': spec.containsKey('states'), ...spec};
  final states = <_Json>[];
  final findings = <_Json>[];
  final artifacts = <_Json>[];
  final ids = <String>{};
  final baseline = _Review(call);
  for (final name in order) {
    final review = name == order.first ? baseline : _Review(call);
    await review.audit(
      effective,
      learn && review == baseline,
      condition: name,
      anchor: anchor,
    );
    final samples = review.summary['conditions'] as List?;
    if (samples != null) {
      final initial = baseline.summary['conditions'] as List;
      for (final (index, row) in samples.indexed) {
        final start = initial[index];
        if (row['viewport'] != start['viewport'] ||
            row['deviceInset'] != start['deviceInset'] ||
            (name != 'largeText' && row['scale'] != start['scale']) ||
            (name != 'simulatedKeyboard' && row['inset'] != start['inset'])) {
          review.missing(
            'condition',
            'The viewport, keyboard or text scale changed during review.',
          );
        }
      }
      if (effective['preview'] == true) {
        final png = review.artifacts
            .where(
              (entry) => (entry is Map ? entry['id'] : entry)
                  .toString()
                  .endsWith('.png'),
            )
            .toList();
        if (png.length != samples.length) {
          if (!review.findings.any((f) => f['kind'] == 'preview')) {
            review.missing(
              'preview',
              'Expected exactly one preview per sample.',
            );
          }
        } else {
          for (final (index, file) in png.indexed) {
            final id = (file is Map ? file['id'] : file) as String;
            if (!ids.add(id)) {
              review.missing(
                'preview',
                'A preview ID was reused for different frames.',
              );
              break;
            }
            artifacts.add({
              'id': id,
              'state': name,
              'viewport': samples[index]['viewport'],
              if (file is Map && file['bytes'] != null) 'bytes': file['bytes'],
            });
          }
        }
      }
    }
    final result = review.result();
    states.add({
      'name': name,
      'passed': result['passed'],
      'incomplete': result['incomplete'],
      'restored': review.restored,
      'measurements': ?samples,
      'issues': ?review.issues,
      if (anchor != null && name == 'largeText' && order.first == 'current')
        'sharedStyles': ?_sharedStyles(baseline, review),
      'compositionChecked': ?review.summary['compositionChecked'],
    });
    for (final finding in review.findings) {
      findings.add({...finding, 'state': name});
    }
    // Don't change the layout again or inspect more controls after an
    // unconfirmed transaction. The workflow will not auto-repair this run.
    if (result['incomplete'] == true) break;
  }
  if (spec['pairs'] case final List pairs) {
    if (states.every((s) => s['incomplete'] == false)) {
      final before = baseline.findings.length;
      await baseline.compare(pairs.cast<Map>());
      findings.addAll(baseline.findings.skip(before));
    }
  }
  final incomplete =
      states.length != order.length ||
      findings.any((f) => f['severity'] == 'incomplete');
  return {
    ...baseline.result(),
    'states': states,
    'incomplete': incomplete,
    'passed': !incomplete && findings.every((f) => f['severity'] == 'advisory'),
    'findings': [
      ...findings.where((f) => f['severity'] != 'advisory'),
      ...findings.where((f) => f['severity'] == 'advisory').take(12),
    ],
    'artifacts': artifacts,
  };
}
