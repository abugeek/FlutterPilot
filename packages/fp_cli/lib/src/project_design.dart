part of 'learned_design.dart';

// Saved data crosses both a process boundary and a session boundary. Select
// only measured style tokens, rechecking the same fields on every read.
final _site = RegExp(r'^(lib/[\w./-]+\.dart):\d+:\d+$');
final _role = RegExp(r'^[\w$/]+ \((light|dark) (ltr|rtl) \d+\.\d{2}\)$');
final _insets = RegExp(r'^\[-?\d+(?:\.\d+)?(?:,-?\d+(?:\.\d+)?){3}\]$');
final _size = RegExp(r'^-?\d+(?:\.\d+)?dp$');
final _font = RegExp(r'^\d+(?:\.\d+)?sp/\d{1,4}$');
final _hex = RegExp(r'^#[0-9A-F]{8}$');

bool _validToken(_Key k, String value) =>
    _role.hasMatch(k.role) &&
    switch (k.property) {
      'padding' || 'margin' => _insets.hasMatch(value),
      'type' => _font.hasMatch(value),
      'color' || 'fill' => _hex.hasMatch(value),
      _ => _size.hasMatch(value),
    };

/// The project lock covers every write. Each reference replaces a named
/// screen. A stale screen remains inspectable but contributes no suggestions.
class DesignMemory {
  DesignMemory(this.store);
  final FeatureStore store;
  static const _limit = 12;

  Map<String, dynamic> _records() {
    final data = store.readDesigns();
    if (data.isEmpty) return {};
    final saved = data['screens'];
    if (saved is! _Json ||
        saved.length > _limit ||
        !saved.keys.every(FeaturePlan.validId.hasMatch)) {
      throw const FormatException('Invalid project design references.');
    }
    return saved;
  }

  static void validateId(String id) {
    if (!FeaturePlan.validId.hasMatch(id)) {
      throw const FormatException(
        'Use a design ID of 1–48 letters, digits, underscores or hyphens.',
      );
    }
  }

  void checkSave(String id, {String? scope}) {
    validateId(id);
    final records = _records();
    if (records.length >= _limit && !records.containsKey(id)) {
      throw const FormatException(
        'Forget a design reference first (12 per project).',
      );
    }
    if (scope != null) {
      checkedFile(store.root, scope, source: true);
      store.revision(scope);
    }
  }

  void forget(String id) {
    validateId(id);
    final records = _records();
    if (!records.containsKey(id)) {
      throw const FormatException('Unknown design ID.');
    }
    records.remove(id);
    store.writeDesigns({'screens': records});
  }

  // A cited file can affect multiple roles or contribute inherited styles.
  // Invalidate the whole named screen when any of its tracked inputs changes.
  Map<String, String> _revisions(
    Iterable<String> files, {
    Map<String, String>? cache,
  }) {
    final known = cache ?? <String, String>{};
    String digest(String path) =>
        known.putIfAbsent(path, () => store.revision(path));
    final revisions = <String, String>{
      'pubspec.yaml': digest('pubspec.yaml'),
      'pubspec.lock': checkedFile(store.root, 'pubspec.lock').existsSync()
          ? digest('pubspec.lock')
          : 'absent',
    };
    for (final path in files) {
      checkedFile(store.root, path, source: true);
      revisions[path] = digest(path);
    }
    return revisions;
  }

  _Json save(String id, Object? samples, {String? scope, int views = 1}) {
    checkSave(id, scope: scope);
    final snapshot = _Snapshot(samples);
    if (!snapshot.complete || snapshot.views.length != views) {
      throw StateError(
        'Incomplete conventions. Use a settled debug app and a current session worker.',
      );
    }
    final frames = <_Json>[];
    final sources = <String>{if (scope != null) scope};
    var learned = 0;
    for (final viewport in snapshot.views) {
      final rows = <_Json>[];
      for (final MapEntry(:key, :value) in snapshot.groups.entries) {
        if (key.viewport != viewport || value.length != 1) continue;
        final row = value.single;
        if (row['count'] < 3 || !_validToken(key, row['value'])) continue;
        final source = row['source'];
        final file = source is String
            ? _site.firstMatch(source)?.group(1)
            : null;
        if (file == null) continue;
        sources.add(file);
        rows.add({'role': key.role, 'property': key.property, ...row});
      }
      if (rows.isEmpty) {
        throw StateError(
          'Need three matching visible peers with a lib/ source at each size. Choose a representative debug screen.',
        );
      }
      learned += rows.length;
      frames.add({'viewport': viewport, 'truncated': false, 'rows': rows});
    }
    final records = _records();
    records[id] = {
      'frames': frames,
      'scope': ?scope,
      'files': _revisions(sources),
    };
    store.writeDesigns({'screens': records});
    return {
      'id': id,
      'learned': learned,
      'viewports': snapshot.views.toList(),
      'scope': ?scope,
      if (snapshot.omitted > 0) 'omitted': snapshot.omitted,
    };
  }

  // No source scans in the common case of an empty library. Cache repeated
  // file checks within one read, never across separate agent requests.
  ProjectDesign recall({String? focus, Map? spec, String? id}) {
    final cache = <String, String>{};
    final library = ProjectDesign(focus);
    final records = _records();
    if (id != null && !records.containsKey(id)) {
      throw const FormatException('Unknown design ID.');
    }
    for (final MapEntry(key: name, value: record) in records.entries) {
      if (id != null && id != name) continue;
      if (record is! _Json || record['files'] is! _Json) {
        throw const FormatException('Invalid design reference.');
      }
      final snapshot = _Snapshot(record['frames']);
      if (!snapshot.complete || snapshot.groups.isEmpty) {
        throw const FormatException('Invalid design samples.');
      }
      final files = <String>{};
      final scope = record['scope'];
      if (scope != null) files.add(scope as String);
      for (final MapEntry(:key, :value) in snapshot.groups.entries) {
        final item = value.single;
        final source = item['source'];
        final file = source is String
            ? _site.firstMatch(source)?.group(1)
            : null;
        if (file == null ||
            item['count'] < 3 ||
            !_validToken(key, item['value'])) {
          throw const FormatException('Invalid design pattern.');
        }
        files.add(file);
      }
      var stale = true;
      try {
        final current = _revisions(files, cache: cache);
        final saved = record['files'] as Map;
        stale =
            saved.length != current.length ||
            current.entries.any((e) => saved[e.key] != e.value);
      } on Object {
        // Missing, linked or oversize inputs must never reach the planner.
      }
      library.screens.add({
        'id': name,
        'stale': stale,
        'scope': ?scope,
        'viewports': snapshot.views.toList(),
        'learned': snapshot.groups.length,
      });
      if (stale) continue;
      if (focus != null && scope == focus) library._focused.add(name);
      for (final MapEntry(:key, :value) in snapshot.groups.entries) {
        if (spec?.containsKey(_category(key.property)) == true) continue;
        library._add(name, key, value.single);
      }
    }
    // Resolve disagreements across all screens first, so narrowing the
    // examples cannot turn a contested value into a recommendation.
    library._narrow();
    return library;
  }

  ProjectDesign available({String? focus, Map? spec}) {
    try {
      return recall(focus: focus, spec: spec);
    } on Object {
      return ProjectDesign(focus)..unavailable = true;
    }
  }
}

/// The exact contextual properties compared on one device. Keep these sets
/// in memory. Counts (or the three displayed findings) cannot show whether
/// a repair fixed one discrepancy by introducing a different one.
class DesignFit {
  final _covered = <_Key>{};
  final _different = <_Key>{};
  int get compared => _covered.length;
  int get differences => _different.length;
  bool preserves(DesignFit prior) =>
      compared > 0 &&
      compared == prior.compared &&
      _covered.containsAll(prior._covered) &&
      prior._different.containsAll(_different);
}

class ProjectDesign {
  ProjectDesign(this.focus);
  final String? focus;
  final screens = <_Json>[];
  final _rules = <_Key, _Json>{};
  final _conflicts = <_Key>{};
  final _support = <_Key, Set<String>>{};
  final _focused = <String>{};
  bool unavailable = false;
  bool get active => _rules.isNotEmpty;
  bool get exists => unavailable || screens.isNotEmpty;

  bool _near(_Json row) {
    final target = focus;
    if (target == null || target.isEmpty) return false;
    return (row['source'] as String).startsWith('$target:') ||
        (row['role'] as String).split(' (').first.split('/').contains(target);
  }

  void _add(String id, _Key key, _Json row) {
    if (_conflicts.contains(key)) return;
    final previous = _rules[key];
    if (previous != null && previous['value'] != row['value']) {
      _rules.remove(key);
      _conflicts.add(key);
      return;
    }
    final next = <String, dynamic>{
      'viewport': key.viewport,
      'role': key.role,
      'property': key.property,
      'from': id,
      ...row,
    };
    final references = _support[key] ??= {};
    references.add(id);
    if (_near(next)) _focused.add(id);
    if (previous != null) {
      final count = references.length;
      if (_near(previous) && !_near(next) ||
          _near(previous) == _near(next) &&
              previous['count'] >= next['count']) {
        previous['references'] = count;
        return;
      }
      next['references'] = count;
    }
    _rules[key] = next;
  }

  void _narrow() {
    if (_focused.isEmpty) return;
    _rules.removeWhere((key, _) => !_support[key]!.any(_focused.contains));
  }

  // A local starting screen always wins, including mixed groups. Do not
  // suggest a saved value for a role that already has live examples.
  void deferTo(Object? samples) {
    final live = _Snapshot(samples);
    for (final key in live.groups.keys) {
      _rules.remove(key);
    }
  }

  // Compare the final audited screen only. Missing roles are normal on
  // other screens. No pass/fail penalty. For equally good repairs keep
  // separate evidence on repeated non-color roles for a final tie-break.
  DesignFit? compare(_Json evidence) {
    final visual = evidence['visual'];
    if (!active || visual is! _Json || visual['incomplete'] != false)
      return null;
    final current = _Snapshot(visual['samples']);
    if (!current.complete) return null;
    final fit = DesignFit();
    var matched = 0;
    final differences = <_Json>[];
    for (final MapEntry(:key, :value) in current.groups.entries) {
      final rule = _rules[key];
      if (rule == null) continue;
      matched++;
      final other = value.where((r) => r['value'] != rule['value']).firstOrNull;
      if (!_color(key.property) &&
          value.fold<int>(0, (sum, row) => sum + (row['count'] as int)) >= 3) {
        fit._covered.add(key);
        if (other != null) fit._different.add(key);
      }
      if (other == null) continue;
      differences.add({
        'kind': 'projectStyleDrift',
        'severity': 'advisory',
        'viewport': key.viewport,
        'role': key.role,
        'property': key.property,
        'actual': other['value'],
        'expected': rule['value'],
        'from': rule['from'],
        'location': ?other['source'],
        'referenceLocation': rule['source'],
        'advice': _advice[key.property],
      });
    }
    if (matched == 0) return null;
    evidence['visual'] = {
      ...visual,
      'designMemory': {'compared': matched, 'differences': differences.length},
      if (differences.isNotEmpty)
        'findings': [...?visual['findings'] as List?, ...differences.take(3)],
    };
    return fit.compared == 0 ? null : fit;
  }

  _Json get summary => describe();

  _Json describe({bool all = false}) {
    if (unavailable) return {'unavailable': true};
    final rows = _rules.values.toList();
    int rank(_Json row) =>
        (_near(row) ? 10000 : 0) +
        (row['references'] as int? ?? 1) * 100 +
        (_color(row['property']) ? 0 : 50) +
        (row['count'] as int).clamp(0, 49);
    rows.sort((a, b) {
      final byRank = rank(b).compareTo(rank(a));
      if (byRank != 0) return byRank;
      return '${a['role']}/${a['property']}/${a['viewport']}'.compareTo(
        '${b['role']}/${b['property']}/${b['viewport']}',
      );
    });
    return {
      'mode': 'suggest',
      'screens': screens.length,
      'stale': screens.where((s) => s['stale'] == true).length,
      'conflicts': _conflicts.length,
      'available': rows.length,
      'patterns': all ? rows : rows.take(6).toList(),
    };
  }
}
