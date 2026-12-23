part of 'feature_store.dart';

/// Optional, machine-local counters. The only names on disk are defined
/// here. In particular, never write prompts, identity, paths or snippets.
class RepairMemory {
  RepairMemory(this.home);
  final Directory home;
  static const _states = {
    'current',
    'largeText',
    'keyboardOpen+largeText',
    'keyboardOpen',
    'simulatedKeyboard',
  };
  static const _signals = {
    'tapTargets': {
      'minimumSize': 'minimumSize:',
      'constraints': 'BoxConstraints(',
    },
    'lowContrast': {'themeColor': 'colorScheme.'},
    'overflows': {
      'flexible': 'Flexible(',
      'wrap': 'Wrap(',
      'scroll': 'SingleChildScrollView(',
    },
    'unlabeled': {'fieldLabel': 'labelText:', 'fieldWidget': 'label: Text('},
    'primaryAction': {
      'standardDensity': 'VisualDensity.standard',
      'keyboardInset': 'viewInsets',
      'textScaler': 'textScalerOf(',
      'minimumSize': 'minimumSize:',
      'scroll': 'SingleChildScrollView(',
    },
    'fieldPair': {
      'constraints': 'LayoutBuilder(',
      'expand': 'Expanded(',
      'wrap': 'Wrap(',
    },
    'sectionStack': {
      'sharedType': 'textTheme.',
      'themeColor': 'colorScheme.',
      'spacing': 'spacing:',
      'alignment': 'CrossAxisAlignment.start',
    },
    'summaryRows': {
      'expand': 'Expanded(',
      'alignment': 'TextAlign.end',
      'sharedType': 'textTheme.',
      'themeColor': 'colorScheme.',
    },
    'emptyState': {
      'typeScale': 'textTheme.',
      'alignment': 'textAlign:',
      'constrain': 'ConstrainedBox(',
    },
  };

  File get _file => checkedFile(home, 'repair-counts-v1.json');

  static bool _valid(String key) {
    final fields = key.split('/');
    return fields.length == 3 &&
        _states.contains(fields.first) &&
        _signals[fields[1]]?.containsKey(fields[2]) == true;
  }

  Map<String, List<int>> _read() {
    final file = _file;
    if (!file.existsSync()) return {};
    if (file.lengthSync() > 16384) {
      throw const FormatException('Invalid repair memory.');
    }
    final data = jsonDecode(file.readAsStringSync());
    if (data is! Map) throw const FormatException('Invalid repair memory.');
    final result = <String, List<int>>{};
    for (final MapEntry(:key, :value) in data.entries) {
      if (key is! String ||
          !_valid(key) ||
          value is! List ||
          value.length != 2 ||
          value.any((n) => n is! int || n < 0 || n > 1000000)) {
        throw const FormatException('Invalid repair memory.');
      }
      result[key] = value.cast<int>();
    }
    return result;
  }

  List<FeatureJson> recall(Map visual, {bool textFields = false}) {
    final states = visual['states'] as List? ?? const [];
    final keyboard = states.contains('keyboardOpen');
    final requested = {
      if (!keyboard) 'current',
      for (final state in states)
        if (keyboard && state == 'largeText')
          'keyboardOpen+largeText'
        else
          state,
    };
    final kinds = (visual['designSpec']?['composition'] as List? ?? const [])
        .map((rule) => rule['check'])
        .toSet();
    if (textFields) kinds.add('unlabeled');
    const general = {'tapTargets', 'lowContrast', 'overflows'};
    final results = <FeatureJson>[];
    for (final entry in _read().entries) {
      final parts = entry.key.split('/');
      final counts = entry.value;
      // A broadly applicable tip needs repeated evidence, not just one
      // coincidence. More specific rules already have a matching plan.
      final recurring = counts.first >= 2 && counts.first > counts.last;
      if (!(kinds.contains(parts[1]) ||
              general.contains(parts[1]) && recurring) ||
          !requested.contains(parts[0]) ||
          counts.first == 0) {
        continue;
      }
      results.add({
        'state': parts[0],
        'check': parts[1],
        'added': _signals[parts[1]]![parts[2]]!,
        'verified': counts.first,
        'persisted': counts.last,
        if (recurring)
          'advice':
              'Check this pattern before editing if the same constraint applies. Verify it on the device.',
      });
    }
    results.sort((a, b) => (b['verified'] as int).compareTo(a['verified']));
    return results.take(4).toList();
  }

  // Record associations only. Restrict to a concrete failure and an
  // addition in the very file identified by the measured rule.
  Set<String> outcomes(
    Map previous,
    Map evidence,
    List edits, {
    required bool passed,
  }) {
    final keys = <String>{};
    if (previous['incomplete'] != false || evidence['incomplete'] != false) {
      return keys;
    }
    final prior = previous['visual'], current = evidence['visual'];
    if (prior is! Map || current is! Map || current['passed'] != passed) {
      return keys;
    }
    final findings = prior['findings'], after = current['findings'];
    if (findings is! List || after is! List) return keys;
    // A changed viewport or a dismissed keyboard can hide a failure even
    // when the edit had no effect. Compare the verified conditions exactly.
    List? samples(Map visual) {
      final states = visual['states'];
      return states is List
          ? [for (final row in states) row['measurements']]
          : null;
    }

    if (jsonEncode(samples(prior)) != jsonEncode(samples(current))) return keys;
    List checkpointSamples(Map visual) => [
      for (final row in visual['checkpoints'] as List? ?? const [])
        [row['phase'], samples(row as Map)],
    ];
    if (jsonEncode(checkpointSamples(prior)) !=
        jsonEncode(checkpointSamples(current)))
      return keys;
    final keyboard = prior['states']?.first['name'] == 'keyboardOpen';
    for (final f in findings.whereType<Map>()) {
      if (!passed &&
          !after.whereType<Map>().any(
            (row) =>
                row['severity'] == 'error' &&
                row['kind'] == f['kind'] &&
                row['phase'] == f['phase'] &&
                row['state'] == f['state'] &&
                row['target'] == f['target'] &&
                row['viewport'] == f['viewport'] &&
                row['rule'] == f['rule'],
          )) {
        continue;
      }
      final state = keyboard && f['state'] == 'largeText'
          ? 'keyboardOpen+largeText'
          : f['state'] ?? 'current';
      final kind = f['kind'];
      // Only learn a field association for an actual, localized-in-source
      // field diagnostic. An unnamed button in the same file is unrelated.
      if (kind == 'unlabeled' &&
          (f['example'] is! String ||
              !(f['example'] as String).startsWith('Text field '))) {
        continue;
      }
      if (const {
        'unlabeled',
        'tapTargets',
        'lowContrast',
        'overflows',
      }.contains(kind)) {
        final phase = f['phase'];
        final screen = phase == null
            ? prior
            : (prior['checkpoints'] as List? ?? const [])
                  .whereType<Map>()
                  .where((s) => s['phase'] == phase)
                  .firstOrNull;
        final states = screen?['states'] as List? ?? const [];
        if (!states.whereType<Map>().any(
          (s) =>
              s['name'] == (f['state'] ?? 'current') &&
              s['measurements'] is List &&
              (s['measurements'] as List).any(
                (m) => m is Map && m['viewport'] is String,
              ),
        ))
          continue;
      }
      final source = f['location'];
      if (!_states.contains(state) ||
          !_signals.containsKey(kind) ||
          f['severity'] != 'error' ||
          source is! String) {
        continue;
      }
      for (final edit in edits) {
        if (!source.startsWith('${edit['path']}:') ||
            edit['before'] is! String ||
            edit['after'] is! String) {
          continue;
        }
        for (final signal in _signals[kind]!.entries) {
          final before = signal.value.allMatches(edit['before']).length;
          final after = signal.value.allMatches(edit['after']).length;
          if (after > before) keys.add('$state/$kind/${signal.key}');
        }
      }
    }
    return keys;
  }

  /// Shared by different projects, serialized independently of project locks.
  void save(Set<String> keys, {required bool passed}) {
    if (keys.isEmpty) return;
    if (!keys.every(_valid)) throw const FormatException('Invalid repair key.');
    home.createSync(recursive: true);
    final lock = checkedFile(
      home,
      'repair-counts.lock',
    ).openSync(mode: FileMode.append);
    try {
      lock.lockSync();
      final data = _read();
      for (final key in keys) {
        final counts = data[key] ??= [0, 0];
        final index = passed ? 0 : 1;
        counts[index] = min(1000000, counts[index] + 1);
      }
      _atomic(_file, utf8.encode(jsonEncode(data)));
    } finally {
      lock.closeSync();
    }
  }
}
