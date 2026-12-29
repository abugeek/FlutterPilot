part of '../fp_server.dart';

// Keep the patch local. Only report positions, never source lines. Limit
// both work and latency on a busy checkout or a large generated diff.
Future<String?> _dartPatch(Directory root) async {
  for (final revision in ['HEAD', '']) {
    final git = await Process.start('git', [
      'diff',
      '--no-ext-diff',
      '--no-textconv',
      '--no-color',
      '--relative',
      '--no-renames',
      '--src-prefix=a/',
      '--dst-prefix=b/',
      '-U16',
      if (revision.isNotEmpty) revision,
      '--',
      'lib/*.dart',
    ], workingDirectory: root.path);
    final timer = Timer(const Duration(milliseconds: 500), git.kill);
    try {
      final errors = git.stderr.drain<void>();
      final bytes = BytesBuilder();
      await for (final chunk in git.stdout) {
        if (bytes.length + chunk.length > 512 * 1024) {
          git.kill();
          await git.exitCode;
          return null;
        }
        bytes.add(chunk);
      }
      await errors;
      final code = await git.exitCode;
      if (code == 0) return utf8.decode(bytes.takeBytes());
      if (code != 128) break;
      // No HEAD in a newly initialised repository. Try the index.
    } finally {
      timer.cancel();
    }
  }
  return null;
}

typedef _Edit = ({
  String file,
  int line,
  String old,
  String code,
  Map<int, String> context,
});

/// Read current line numbers from unified diff hunks. Pair a replacement
/// with its old text only for an unambiguous one-line substitution.
List<_Edit> _edits(String patch) {
  final header = RegExp(r'^\+\+\+ b/(lib/[\w./ -]+\.dart)\s*$');
  final hunk = RegExp(r'^@@ -[\d,]+ \+(\d+)');
  String? file;
  var line = 0;
  var context = <int, String>{};
  final lines = const LineSplitter().convert(patch);
  final edits = <_Edit>[];
  for (var i = 0; i < lines.length; i++) {
    final s = lines[i];
    if (s.startsWith('diff --git ')) {
      file = null;
      line = 0;
    } else if (line == 0 && s.startsWith('+++ ')) {
      file = header.firstMatch(s)?[1];
    } else if (s.startsWith('@@ ')) {
      line = int.tryParse(hunk.firstMatch(s)?[1] ?? '') ?? 0;
      context = {};
    } else if (file != null &&
        line > 0 &&
        (s.startsWith(' ') || s.startsWith('+'))) {
      final code = s.substring(1);
      context[line] = code;
      if (s.startsWith('+') &&
          code.length <= 500 &&
          code.trim().isNotEmpty &&
          !code.trimLeft().startsWith('//')) {
        final paired =
            lines[i - 1].startsWith('-') &&
            !lines[i - 2].startsWith('-') &&
            (i + 1 == lines.length || !lines[i + 1].startsWith('+'));
        edits.add((
          file: file,
          line: line,
          code: code,
          old: paired ? lines[i - 1].substring(1) : '',
          context: context,
        ));
      }
      line++;
    }
  }
  return edits;
}

String? _at(String? raw, String package) {
  if (raw == null) return null;
  if (raw.startsWith('package:$package/')) {
    raw = 'lib/${raw.substring(package.length + 9)}';
  }
  return RegExp(r'^(lib/[^:]+\.dart:\d+)(?::\d+)?$').firstMatch(raw)?[1];
}

bool _literalIn(String code, String? value) =>
    value != null &&
    value.isNotEmpty &&
    (code.contains("'$value'") || code.contains('"$value"'));

/// A local argument of the reported widget, not just a nearby line.
bool _inside(_Edit e, String? at) {
  if (at == null || !at.startsWith('${e.file}:')) return false;
  final start = int.parse(at.split(':').last);
  if (start == e.line) return true;
  final opening = e.context[start];
  if (opening == null || start > e.line || !opening.trimRight().endsWith('(')) {
    return false;
  }
  final indent = opening.length - opening.trimLeft().length;
  for (var i = start + 1; i <= e.line; i++) {
    final s = e.context[i] ?? '';
    if (s.trim().isNotEmpty && s.length - s.trimLeft().length <= indent) {
      return false;
    }
  }
  return true;
}

int _similarity(String a, String b) {
  if (a == b) return 100;
  final shorter = min(a.length, b.length);
  if (shorter < 3) return 0;
  var n = 0;
  while (n < shorter && a[n] == b[n]) {
    n++;
  }
  return n >= 3 && n * 2 >= shorter ? 100 * n ~/ max(a.length, b.length) : 0;
}

String _quote(String s) =>
    jsonEncode(Redaction.text(s.replaceAll(RegExp(r'\s+'), ' ')));

/// Evidence only. No retry or inferred pass, and no ranking by recency or
/// file proximity alone. A screen sample is later than the failed check.
String failureDiagnosis({
  required String? patch,
  required String package,
  Map args = const {},
  String? kind,
  String? tap,
  String? location,
  bool overflow = false,
  String? caught,
  bool unmocked = false,
  Map screen = const {},
}) {
  final key = args['key'] as String?;
  final expected = args['text'] as String?;
  final private =
      Redaction.isSecret(key ?? '') ||
      (key != null && expected != null && kind != 'valueMismatch');
  final wanted = expected ?? key;
  // Bind the literal to its argument. A line can contain both a Text
  // and a ValueKey, and only the latter may have changed.
  bool replaced(_Edit e) {
    if (!_literalIn(e.old, wanted) || _literalIn(e.code, wanted)) return false;
    final prefix = RegExp(
      expected == null
          ? r'\b(?:(?:Text|Key|ValueKey)\s*\(|(?:label|title|tooltip|hintText)\s*:)\s*'
          : r'\b(?:Text\s*\(|(?:label|title|tooltip|hintText)\s*:)\s*',
    );
    return prefix
        .allMatches(e.old)
        .any(
          (m) =>
              e.old.startsWith("'$wanted'", m.end) ||
              e.old.startsWith('"$wanted"', m.end),
        );
  }

  final visible = (screen['visible'] as List? ?? []).whereType<Map>();
  final route = screen['route'];
  final loading = kind == 'loading' || screen['loading'] == true;
  final origin = _at(location, package);
  final state = _at(caught?.split(' at ').last, package);
  final candidates = <({String at, int score, String why})>[];
  final edits = _edits(patch ?? '');
  Map? near;
  var best = 0;
  String? found;
  final keyed = visible.where((w) => w['key'] == key && key != null).toList();
  final label =
      kind == 'valueMismatch' &&
      keyed.length == 1 &&
      keyed.single['text'] != null;
  if (!private &&
      wanted != null &&
      wanted.isNotEmpty &&
      wanted.length <= 120 &&
      (key == null || expected == null || label) &&
      args['enabled'] == null &&
      kind != 'ambiguous') {
    for (final w in label ? keyed : visible) {
      for (final field in [if (expected == null) 'key', 'text']) {
        final value = w[field];
        if (value is! String || value.isEmpty) continue;
        final score = label ? 100 : _similarity(wanted, value);
        if (score > best) {
          near = w;
          found = value;
          best = score;
        }
      }
    }
  }
  final tapped = tap == null
      ? null
      : visible.where((w) => w['key'] == tap || w['text'] == tap).singleOrNull;
  String? source(Map? w) => _at(w?['source'] as String?, package);
  final control = source(tap == null ? keyed.singleOrNull : tapped);
  final later =
      found == wanted &&
      found != null &&
      (kind == 'textNotVisible' || kind == 'notFound' || kind == 'timeout') &&
      args['gone'] != true &&
      args['visibility'] != 'actionable';
  final lines = <String>[];
  if (unmocked) {
    lines.add('Unmocked HTTP request blocked. Check scenario mocks.');
  } else if (caught != null) {
    lines.add('The app caught an error in Riverpod state.');
  } else if (later) {
    lines.add('Target visible on recheck. Possibly flaky timing.');
  } else if (kind == 'notActionable' &&
      keyed.singleOrNull?['disabled'] == true) {
    lines.add('The control is disabled.');
  } else if (loading) {
    lines.add('Progress indicator present. Content may still be loading.');
  } else if (!private &&
      location == null &&
      wanted != null &&
      wanted.length <= 120) {
    for (final e in edits) {
      if (label || !replaced(e)) {
        continue;
      }
      final replacement = visible
          .where(
            (w) =>
                _inside(e, source(w)) &&
                _literalIn(
                  e.code,
                  w[expected != null ? 'text' : 'key'] as String?,
                ),
          )
          .singleOrNull;
      if (replacement != null) {
        near = replacement;
        found = near[expected != null ? 'text' : 'key'] as String;
        break;
      }
    }
    if (found != null && found != wanted) {
      lines.add(
        'Expected ${_quote(wanted)}, ${label ? "found" : "nearby"} ${_quote(found)}.',
      );
    } else if (tap != null &&
        route is String &&
        route.startsWith('/') &&
        route.length < 100) {
      lines.add('Route after tap: ${_quote(route)}.');
    }
  }

  for (final e in edits) {
    final at = '${e.file}:${e.line}';
    void rank(int score, String why) =>
        candidates.add((at: at, score: score, why: why));
    if (origin == at || state == at) {
      rank(
        100,
        state == at ? 'Riverpod error frame' : 'reported error location',
      );
    } else if (overflow &&
        _inside(e, origin) &&
        RegExp(
          r'''\b(Text|width|height|padding|fontSize|children|SizedBox)\b|^\s*['"]''',
        ).hasMatch(e.code)) {
      rank(80, 'inside the overflowing widget');
    } else if (location != null || caught != null || unmocked || later) {
      continue;
    } else if (!label && !private && replaced(e)) {
      rank(
        90,
        expected == null
            ? 'replaced the requested key or label'
            : 'replaced expected text. Update the check if intentional',
      );
    } else if (found != null &&
        found != wanted &&
        _inside(e, source(near)) &&
        (label || (e.old.contains('Text(') && e.code.contains('Text('))) &&
        e.code.split(',').first.trim() != e.old.split(',').first.trim()) {
      rank(85, label ? 'builds the differing label' : 'builds the nearby text');
    } else if (route is String &&
        route.startsWith('/') &&
        tap != null &&
        _literalIn(e.code, route) &&
        RegExp(r'\b(push|go|pushNamed|replace)\(').hasMatch(e.code)) {
      rank(80, 'navigates to the observed route');
    } else if ((tap != null ||
            kind == 'enabledMismatch' ||
            kind == 'notActionable' ||
            kind == null) &&
        _inside(e, control) &&
        RegExp(r'\b(onPressed|onTap|onChanged|enabled)\s*:').hasMatch(e.code)) {
      rank(
        75,
        tap == null
            ? 'control handler or enabled state'
            : 'handler of the preceding tap target',
      );
    } else if (label && source(near)?.startsWith('${e.file}:') == true) {
      final text = e.context[int.parse(source(near)!.split(':').last)];
      final write = RegExp(
        r'^\s*(\w{3,})\s*[-+*/?]?=[^=]',
      ).firstMatch(e.code)?[1];
      if (write != null &&
          text != null &&
          RegExp(r'\$\{?' + write + r'\b').hasMatch(text)) {
        rank(70, 'assigns a name interpolated in the label');
      }
    }
  }
  candidates.sort((a, b) => b.score.compareTo(a.score));
  // No match proves nothing: in trials the edit was still the cause.
  for (final c in candidates.take(3 - lines.length)) {
    lines.add('Possible edit ${c.at} — ${c.why}.');
  }
  return lines.map((s) => '\n  $s').join();
}

extension on _FlutterPilotServerBase {
  /// An unavailable VM or Git must never replace the original failure.
  Future<String> _why({
    HeadlessFlow? flow,
    int? step,
    Map args = const {},
    String? kind,
    Map? error,
    String? caught,
    bool unmocked = false,
  }) async {
    final context = _activeContext;
    final vm = context?.service;
    if (context == null || vm == null) return '';
    try {
      final generation = context.connectionGeneration;
      String? tap;
      final steps = flow?.steps;
      if (steps != null && step != null && step > 0 && step <= steps.length) {
        final failed = chainStep(steps[step - 1]);
        if (failed != null &&
            const {
              'tap_widget',
              'wait_for',
              'assert_widget',
            }.contains(failed.tool)) {
          args = failed.arguments;
          if (failed.tool == 'wait_for') kind = 'timeout';
        }
        final previous = step > 1 ? chainStep(steps[step - 2]) : null;
        if (previous?.tool == 'tap_widget') {
          tap = widgetTarget(previous!.arguments);
        }
      }
      var root = _flow?.build.root;
      if (root == null) {
        final id = await _uiIsolateId(vm, context.cachedMainIsolateId);
        final entry = id == null ? null : await _appEntrypoint(vm, id);
        if (entry == null) return '';
        root = Directory(entry.root);
      }
      final screen = error != null || unmocked
          ? null
          : await _callExtensionRaw('ext.flutterpilot.getSummary', {
              'failure': 'true',
            });
      if (flow == null && error == null) {
        final res = await _callExtensionRaw('ext.flutterpilot.getErrors', {});
        final fresh = errorsByReload(
          (res.data?['errors'] as List? ?? [])
              .whereType<Map<String, dynamic>>()
              .toList(),
          context.lastReload,
          cursor: context.reloadCursor,
        ).since;
        if (fresh.isNotEmpty) {
          error =
              (errorsVerdict(since: [fresh.last], before: [])['errors'] as List)
                  .first;
        }
        if (listedToolNames.contains('get_state')) {
          final state = await _callExtensionRaw(
            'ext.flutterpilot.getRiverpodStates',
            {},
          );
          caught = caughtStateError('${state.data?['states']}');
        }
      }
      String? patch;
      try {
        patch = await _dartPatch(root);
      } on ProcessException {
        // Git is optional.
      }
      if (!identical(_activeContext, context) ||
          generation != context.connectionGeneration) {
        return '';
      }
      return failureDiagnosis(
        patch: patch,
        package: headlessAppName(root),
        args: args,
        kind: kind,
        tap: tap,
        location: error?['location'],
        overflow: error?['kind'] == 'overflow',
        caught: caught,
        unmocked: unmocked,
        screen: screen?.data ?? const {},
      );
    } catch (_) {
      return '';
    }
  }
}
