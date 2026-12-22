import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'feature_checks.dart';
import 'feature_probe.dart';
import 'visual_review.dart';

part 'repair_memory.dart';

String _digest(List<int> data) => sha256.convert(data).toString();

String _nonce() =>
    base64Url.encode(List.generate(12, (_) => Random.secure().nextInt(256)));

/// Paths from project files and agent output must stay inside the chosen
/// project. Refuse symlinks, alternate data streams and parent traversal.
File checkedFile(Directory root, String relative, {bool source = false}) {
  final parts = relative.split('/');
  if (relative.contains('\\') ||
      relative.contains(':') ||
      parts.any(
        (s) =>
            s.isEmpty ||
            s == '.' ||
            s == '..' ||
            s.endsWith(' ') ||
            s.endsWith('.') ||
            s.contains('\u0000'),
      ) ||
      (source &&
          (!relative.startsWith('lib/') ||
              !relative.endsWith('.dart') ||
              !RegExp(r'^[a-zA-Z0-9_./-]+$').hasMatch(relative) ||
              relative.endsWith('.g.dart') ||
              relative.endsWith('.freezed.dart')))) {
    throw const FormatException('Use an app-relative path to a regular file.');
  }
  var current = root.path;
  for (final part in parts) {
    current = p.join(current, part);
    if (FileSystemEntity.typeSync(current, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FormatException(
        'Linked paths are not supported for feature files.',
      );
    }
  }
  return File(current);
}

void _atomic(File destination, List<int> data) {
  final temp = File('${destination.path}.${_nonce()}.tmp');
  try {
    temp.createSync(exclusive: true);
    temp.writeAsBytesSync(data, flush: true);
    temp.renameSync(destination.path);
  } finally {
    if (temp.existsSync()) temp.deleteSync();
  }
}

/// Small local knowledge base. Human-authored notes are explicit. Derived
/// history has counts and verdicts only, never screen contents or edit text.
class FeatureStore {
  FeatureStore(this.root);
  final Directory root;
  static const _base = '.dart_tool/flutterpilot/features';
  File _file(String name) => checkedFile(root, '$_base/$name');
  Future<T> exclusive<T>(Future<T> Function() run) async {
    final file = _file('owner.lock');
    file.parent.createSync(recursive: true);
    final lock = file.openSync(mode: FileMode.append);
    try {
      try {
        lock.lockSync();
      } on FileSystemException {
        throw StateError('A feature run is already using this project.');
      }
      return await run();
    } finally {
      lock.closeSync();
    }
  }

  FeatureJson _read(String key) {
    final file = _file(key);
    if (!file.existsSync()) return {};
    if (file.lengthSync() > 1024 * 1024) {
      throw const FormatException('Feature record is oversized.');
    }
    final data = jsonDecode(file.readAsStringSync());
    if (data is! FeatureJson || data['version'] != 1) {
      throw const FormatException('Unknown feature record version.');
    }
    return data;
  }

  void _save(String name, FeatureJson data) {
    final bytes = utf8.encode(jsonEncode({...data, 'version': 1}));
    if (bytes.length > 1024 * 1024) {
      throw const FormatException('Feature record exceeds 1 MiB.');
    }
    _atomic(_file(name), bytes);
  }

  // Keep opt-in visual references separate from human-authored notes.
  FeatureJson readDesigns() => _read('designs.json');
  void writeDesigns(FeatureJson data) => _save('designs.json', data);

  String revision(String path) {
    final file = checkedFile(root, path);
    if (!file.existsSync() || file.lengthSync() > 1024 * 1024) {
      throw const FormatException('Choose an existing scope under 1 MiB.');
    }
    return _digest(file.readAsBytesSync());
  }

  FeatureJson memory({String? focus}) {
    final stored = _read('knowledge.json');
    final notes = <FeatureJson>[];
    for (final m in (stored['notes'] as List?) ?? const []) {
      var stale = false;
      final scope = m['scope'] as String?;
      if (scope != null) {
        try {
          stale = revision(scope) != m['revision'];
        } on Object {
          stale = true;
        }
      }
      notes.add({
        'id': m['id'],
        'kind': m['kind'],
        'note': m['note'],
        'scope': ?scope,
        'stale': stale,
      });
    }
    final prioritized = focus == null
        ? notes
        : [
            ...notes.where((n) => n['scope'] == focus),
            ...notes.where((n) => n['scope'] != focus),
          ];
    return {'notes': prioritized, 'history': stored['history'] ?? []};
  }

  void note(
    String id, {
    String? text,
    String kind = 'decision',
    String? scope,
  }) {
    if (!FeaturePlan.validId.hasMatch(id) ||
        !const {'decision', 'pattern', 'pitfall'}.contains(kind)) {
      throw const FormatException('Invalid note ID or kind.');
    }
    final data = _read('knowledge.json');
    final notes = (data['notes'] as List?) ?? [];
    final existed = notes.any((n) => n['id'] == id);
    notes.removeWhere((n) => n['id'] == id);
    if (text == null && !existed) {
      throw const FormatException('No matching project note.');
    }
    if (text != null) {
      if (text.trim().isEmpty ||
          text.length > 600 ||
          notes.length >= 64 ||
          RegExp(
            r'(?:bearer\s+|(?:token|api[_-]?key|password|secret)\s*[:=]|-----BEGIN .*PRIVATE KEY|https?://\S+@\S+)',
            caseSensitive: false,
          ).hasMatch(text)) {
        throw const FormatException(
          'Use up to 64 non-sensitive notes of 1–600 characters.',
        );
      }
      notes.insert(0, {
        'id': id,
        'kind': kind,
        'note': text,
        'scope': ?scope,
        if (scope != null) 'revision': revision(scope),
      });
    }
    data['notes'] = notes;
    _save('knowledge.json', data);
  }

  String? get pending => _read('pending.json')['run'] as String?;

  void begin(String id) {
    final prior = pending;
    if (prior != null) {
      throw StateError(
        'Inspect the app and worktree for $prior. Use fp feature show $prior and fp feature acknowledge $prior before starting another run.',
      );
    }
    _save('pending.json', {'run': id});
  }

  void acknowledge(String run) {
    if (run != pending) {
      throw StateError('No matching interrupted feature run.');
    }
    _file('pending.json').deleteSync();
  }

  String checkpoint(String run, FeatureJson report) {
    if (!FeaturePlan.validId.hasMatch(run)) {
      throw const FormatException('Invalid run ID.');
    }
    if (utf8.encode(jsonEncode(report)).length > 980 * 1024) {
      _save('$run.json', {
        for (final field in [
          'run',
          'feature',
          'started',
          'stage',
          'status',
          'files',
          'passed',
          'elapsedMs',
          'rollback',
          'comparison',
          'reason',
        ])
          field: ?report[field],
        'truncated': true,
        'attemptCount': (report['attempts'] as List?)?.length ?? 0,
      });
    } else {
      _save('$run.json', report);
    }
    return _file('$run.json').path;
  }

  FeatureJson readRun(String run) {
    if (!FeaturePlan.validId.hasMatch(run) || !run.startsWith('run-')) {
      throw const FormatException('Pass a feature run ID.');
    }
    final record = _read('$run.json');
    if (record.isEmpty) throw const FormatException('Unknown run.');
    return record;
  }

  void record(FeatureJson entry) {
    final data = _read('knowledge.json');
    data['history'] = [entry, ...((data['history'] as List?) ?? []).take(19)];
    _save('knowledge.json', data);
  }

  String startId() => 'run-${_nonce()}';
}

/// Snapshot only lib sources. A review response is valid for one revision.
/// The full source stays on disk. Only the digest and small change lists
/// are sent to the orchestration layer.
Map<String, String> sourceRevision(Directory root) {
  final lib = Directory(checkedFile(root, 'lib').path);
  final files = <String, String>{};
  if (!lib.existsSync()) {
    throw const FormatException('Target project has no lib directory.');
  }
  var size = 0;
  for (final file in lib.listSync(recursive: true, followLinks: false)) {
    if (file is! File || !file.path.endsWith('.dart')) continue;
    size += file.lengthSync();
    if (size > 96 * 1024 * 1024 || files.length >= 10000) {
      throw const FormatException(
        'Source guard limit reached (96 MiB or 10,000 Dart files).',
      );
    }
    files[p.relative(file.path, from: root.path).replaceAll('\\', '/')] =
        _digest(file.readAsBytesSync());
  }
  return files;
}

bool sameSources(Map<String, String> a, Map<String, String> b) =>
    a.length == b.length && a.keys.every((k) => a[k] == b[k]);

/// Safe to show in the run report. Never include the proposed or current
/// file contents (or an unvalidated path) in diagnostics.
class EditMismatch extends FormatException {
  EditMismatch(int index, String description)
    : super('Builder edit $index $description');
}

// Match LF-based model output against CRLF checkouts and vice versa. Never
// normalize other whitespace or guess a convention for mixed line endings.
String? _lineEnding(String content) {
  if (!content.contains('\n')) return null;
  if (!content.contains('\r')) return '\n';
  final rest = content.replaceAll('\r\n', '');
  return rest.contains('\r') || rest.contains('\n') ? null : '\r\n';
}

String _adaptLines(String value, String? ending) {
  if (ending == null || !value.contains('\n')) return value;
  final lf = value.replaceAll('\r\n', '\n');
  return ending == '\n' ? lf : lf.replaceAll('\n', '\r\n');
}

/// Compare-and-replace edits in existing app directories. All hunks are
/// checked before a write. A failed verification restores only our own bytes.
class FeatureEdits {
  FeatureEdits(this.root, {FeatureJson visual = const {}})
    : designSpec = visual['designSpec'],
      viewportWidth = smallestReviewWidth(visual);
  final int? viewportWidth;
  final FeatureJson? designSpec;
  final Directory root;
  final _original = <String, List<int>?>{};
  final _last = <String, String>{};
  List<String> get files => _last.keys.toList();
  List<FeatureJson> reloadHints = const [];
  List<FeatureJson> layoutHints = const [];
  // An offline check never writes or authorizes an apply. Read only the
  // selected files. Applying always rechecks the full workflow revision.
  List<String> check(Object? raw) => _stage(raw, null).outputs.keys.toList();

  ({Map<String, List<int>> outputs, Map<String, List<int>?> originals}) _stage(
    Object? raw,
    Map<String, String>? expected,
  ) {
    if (raw is! List || raw.isEmpty || raw.length > 24) {
      throw const FormatException(
        'A builder must return 1–24 exact replacements.',
      );
    }
    if (expected != null && !sameSources(expected, sourceRevision(root))) {
      throw StateError(
        'App source changed outside the workflow. Inspect before retrying.',
      );
    }
    final staged = <String, String>{};
    final originals = <String, List<int>?>{};
    final endings = <String, String?>{};
    for (final (index, item) in raw.indexed) {
      if (item is! FeatureJson ||
          item.length != 3 ||
          !item.containsKey('before') ||
          item['path'] is! String ||
          item['after'] is! String) {
        throw const FormatException('Each edit needs path, before and after.');
      }
      final name = item['path'] as String;
      if (staged.keys.any(
        (k) => k != name && k.toLowerCase() == name.toLowerCase(),
      )) {
        throw const FormatException('Ambiguous edit path.');
      }
      final file = checkedFile(root, name, source: true);
      if (!file.parent.existsSync()) {
        throw const FormatException('Use an existing lib directory.');
      }
      if (!originals.containsKey(name)) {
        if (file.existsSync() && file.lengthSync() > 1024 * 1024) {
          throw const FormatException('Edited file exceeds 1 MiB.');
        }
        originals[name] = file.existsSync() ? file.readAsBytesSync() : null;
        if (expected != null &&
            (originals[name] == null ? null : _digest(originals[name]!)) !=
                expected[name]) {
          throw StateError('Stale source. Reinspect.');
        }
      }
      final before = item['before'];
      final after = item['after'] as String;
      final content =
          staged[name] ??
          (originals[name] == null ? null : utf8.decode(originals[name]!));
      if (content == null) {
        if (before != null || after.trim().isEmpty) {
          throw const FormatException(
            'New files require null before and nonempty Dart source.',
          );
        }
        staged[name] = after;
      } else {
        if (before is! String || before.trim().isEmpty) {
          throw EditMismatch(index + 1, 'needs a nonempty before string.');
        }
        final ending = endings.putIfAbsent(name, () => _lineEnding(content));
        final anchor = _adaptLines(before, ending);
        final replacement = _adaptLines(after, ending);
        final first = content.indexOf(anchor);
        if (first == -1) {
          throw EditMismatch(
            index + 1,
            'did not match. Reread the current source and check indentation and earlier edits.',
          );
        }
        if (first != content.lastIndexOf(anchor)) {
          throw EditMismatch(
            index + 1,
            'matched more than once. Include more surrounding context.',
          );
        }
        if (anchor == replacement) {
          throw EditMismatch(index + 1, 'would leave the source unchanged.');
        }
        staged[name] = content.replaceRange(
          first,
          first + anchor.length,
          replacement,
        );
      }
    }
    final outputs = <String, List<int>>{};
    for (final entry in staged.entries) {
      // utf8.decode consumes a leading byte order mark. Keep it on write.
      final original = originals[entry.key];
      final bytes = utf8.encode(switch (original) {
        [0xef, 0xbb, 0xbf, ...] => '\uFEFF${entry.value}',
        _ => entry.value,
      });
      outputs[entry.key] = bytes;
      if (entry.value.trim().isEmpty ||
          bytes.length > 1024 * 1024 ||
          (original != null &&
              (expected?[entry.key] ?? _digest(original)) == _digest(bytes))) {
        throw const FormatException('Empty, unchanged or oversized output.');
      }
    }
    final issues = <FeatureJson>[];
    final hints = <FeatureJson>[];
    final layout = <FeatureJson>[];
    final manifest = checkedFile(root, 'pubspec.yaml');
    final features =
        manifest.existsSync() && manifest.lengthSync() <= 256 * 1024
        ? appLanguageFeatures(manifest.readAsStringSync())
        : null;
    for (final entry in staged.entries) {
      final original = originals[entry.key];
      issues.addAll(
        checkDartChange(
          entry.key,
          original == null ? null : utf8.decode(original),
          entry.value,
          reloadHints: hints,
          layoutHints: layout,
          designSpec: designSpec,
          viewportWidth: viewportWidth,
          features: features,
        ),
      );
      if (issues.length >= 5) break;
    }
    if (issues.isNotEmpty) throw ProposalRejected(issues.take(5).toList());
    reloadHints = hints;
    layoutHints = layout;
    return (outputs: outputs, originals: originals);
  }

  List<String> apply(Object? raw, Map<String, String> expected) {
    final (:outputs, :originals) = _stage(raw, expected);
    for (final entry in outputs.entries) {
      final file = checkedFile(root, entry.key, source: true);
      final bytes = entry.value;
      if (file.existsSync()) {
        if (_digest(file.readAsBytesSync()) != expected[entry.key]) {
          throw StateError('Source changed before write.');
        }
        _atomic(file, bytes);
      } else {
        if (expected.containsKey(entry.key)) {
          throw StateError('Source disappeared before write.');
        }
        file.createSync(exclusive: true);
        try {
          file.writeAsBytesSync(bytes, flush: true);
        } on Object {
          if (file.existsSync() && file.lengthSync() == 0) file.deleteSync();
          rethrow;
        }
      }
      _original.putIfAbsent(entry.key, () => originals[entry.key]);
      _last[entry.key] = _digest(bytes);
    }
    return outputs.keys.toList();
  }

  // The same staging, source revision and rollback rules as a builder edit.
  // This proposal stays in memory and is never included in the report.
  FeatureJson? styleCorrection(FeatureJson drift) {
    final site = RegExp(
      r'^(lib/[a-zA-Z0-9_./-]+\.dart):(\d{1,8}):(\d{1,8})$',
    ).firstMatch(drift['location'] as String);
    if (site == null) return null;
    final path = site[1]!;
    final original = _original[path];
    if (original == null || !_last.containsKey(path)) return null;
    final file = checkedFile(root, path, source: true);
    if (file.lengthSync() > 1024 * 1024) return null;
    final bytes = file.readAsBytesSync();
    if (_digest(bytes) != _last[path])
      throw StateError('Source changed before style correction.');
    final before = utf8.decode(bytes);
    final manifest = checkedFile(root, 'pubspec.yaml');
    final after = restoreStyleLiteral(
      utf8.decode(original),
      before,
      line: int.parse(site[2]!),
      column: int.parse(site[3]!),
      property: drift['property'],
      actual: drift['actual'],
      expected: drift['expected'],
      features: manifest.existsSync() && manifest.lengthSync() <= 256 * 1024
          ? appLanguageFeatures(manifest.readAsStringSync())
          : null,
    );
    if (after == null) return null;
    return {'path': path, 'before': before, 'after': after};
  }

  List<String> rollback() {
    final conflicts = <String>[];
    for (final name in _last.keys.toList().reversed) {
      try {
        final file = checkedFile(root, name, source: true);
        if (!file.existsSync() ||
            _digest(file.readAsBytesSync()) != _last[name]) {
          conflicts.add(name);
          continue;
        }
        final before = _original[name];
        if (before == null) {
          file.deleteSync();
        } else {
          _atomic(file, before);
        }
      } on Object {
        conflicts.add(name);
      }
    }
    return conflicts;
  }
}
