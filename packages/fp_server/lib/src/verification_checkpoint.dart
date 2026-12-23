import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'verification.dart';

/// Private recovery state. Never serialize feature labels, step arguments,
/// results, service addresses, screenshots or HTTP data. Their contents are
/// arbitrary app data. Completed reports remain separate from this journal.
class VerificationCheckpoint {
  VerificationCheckpoint(Directory root, this.app)
    : file = File(
        '${root.path}/.dart_tool/flutterpilot/verification-$app.json',
      ) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(app)) {
      throw ArgumentError('Invalid app instance key.');
    }
  }

  final File file;
  final String app;
  String? _revision;
  static final _random = Random.secure();
  static String _id() =>
      base64Url.encode(List.generate(12, (_) => _random.nextInt(256)));

  // A single verification admits only one evidence-producing call at a time.
  // Keep recent receipts bounded. An unresolved one always stays at the head.
  final _receipts = <({String id, String outcome})>[];
  static const _limit = 128;
  static const _outcomes = {
    'pending',
    'unknown',
    'confirmed',
    'unsent',
    'applied',
    'not_applied',
  };

  String? get unresolved {
    final last = _receipts.lastOrNull;
    return last != null &&
            (last.outcome == 'pending' || last.outcome == 'unknown')
        ? last.id
        : null;
  }

  bool get exists => file.existsSync();
  bool get current =>
      _revision == null ? !exists : exists && _read()['revision'] == _revision;

  Map<String, dynamic> _read() {
    if (file.lengthSync() > 256 * 1024) throw const FormatException();
    final data = jsonDecode(file.readAsStringSync());
    if (data is! Map<String, dynamic> ||
        data['version'] != 1 ||
        data['app'] != app ||
        data['revision'] is! String ||
        data['verdicts'] is! List ||
        data['writes'] is! List ||
        data['started'] is! int ||
        (data['current'] != null && data['current'] is! int)) {
      throw const FormatException('Wrong app or checkpoint version.');
    }
    return data;
  }

  /// Write before calling the app. A crash at any point until the receipt is
  /// updated means the result is unknown. Recovery never resubmits a tool.
  String begin(Verification v) {
    if (unresolved != null) throw StateError('A previous write is unresolved.');
    final id = _id();
    _receipts.add((id: id, outcome: 'pending'));
    final evicted = _receipts.length > _limit ? _receipts.removeAt(0) : null;
    try {
      save(v);
    } catch (_) {
      _receipts.removeLast();
      if (evicted != null) _receipts.insert(0, evicted);
      rethrow;
    }
    return id;
  }

  void complete(Verification v, String id, String outcome) {
    if (id != unresolved ||
        !_outcomes.contains(outcome) ||
        outcome == 'pending') {
      throw StateError('No matching unresolved request.');
    }
    final previous = _receipts.last;
    _receipts.last = (id: id, outcome: outcome);
    try {
      save(v);
    } catch (_) {
      _receipts.last = previous;
      rethrow;
    }
  }

  void save(Verification v) {
    if (!current) throw StateError('Writer changed. Resume before continuing.');
    final revision = _id();
    final data = jsonEncode({
      'version': 1,
      'app': app,
      'revision': revision,
      'started': v.started.millisecondsSinceEpoch,
      'current': v.current?.index,
      'verdicts': [for (final c in v.criteria) c.verdict.name],
      'writes': [
        for (final w in _receipts) {'id': w.id, 'outcome': w.outcome},
      ],
    });
    if (data.length > 256 * 1024) {
      throw StateError('Verification is too large to save.');
    }
    file.parent.createSync(recursive: true);
    final temp = File('${file.path}.$revision.tmp');
    try {
      temp.writeAsStringSync(data, flush: true);
      temp.renameSync(file.path);
      _revision = revision;
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }

  Verification restore() {
    final data = _read();
    final verdicts = data['verdicts'] as List;
    final active = data['current'] as int?;
    final writes = data['writes'] as List;
    final values = Verdict.values.asNameMap();
    final started = data['started'] as int;
    if (verdicts.isEmpty ||
        verdicts.any((v) => !values.containsKey(v)) ||
        started < 0 ||
        started > 8640000000000000 ||
        writes.length > _limit ||
        (active != null && (active < 1 || active > verdicts.length))) {
      throw const FormatException();
    }
    _receipts.clear();
    for (final w in writes) {
      if (w is! Map || w['id'] is! String || w['outcome'] is! String) {
        throw const FormatException();
      }
      final id = w['id'] as String;
      final outcome = w['outcome'] as String;
      if (unresolved != null ||
          !_outcomes.contains(outcome) ||
          !RegExp(r'^[A-Za-z0-9_-]{16}$').hasMatch(id)) {
        throw const FormatException();
      }
      _receipts.add((
        id: id,
        outcome: outcome == 'pending' ? 'unknown' : outcome,
      ));
    }
    final v = Verification('Resumed verification', [
      for (var i = 1; i <= verdicts.length; i++) 'Criterion $i',
    ], started: DateTime.fromMillisecondsSinceEpoch(started));
    for (final c in v.criteria) {
      final previous = values[verdicts[c.index - 1]]!;
      // The open criterion has not had final app errors collected. Recheck
      // its postcondition before giving credit. A known failure still sticks.
      if (active != c.index || previous == Verdict.fail) {
        c.restored = previous;
      }
      if (active == c.index) v.current = c;
    }
    _revision = data['revision'] as String;
    return v;
  }

  void finish() {
    if (unresolved != null || !current) {
      throw StateError('Checkpoint changed or unresolved.');
    }
    if (exists) file.deleteSync();
  }
}
