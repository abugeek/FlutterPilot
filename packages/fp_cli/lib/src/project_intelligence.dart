import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

part 'source_conventions.dart';

/// A local, bounded source survey. All locations are relative to the app.
/// This is a lexical index, not a resolved Dart analysis or a runtime trace.
/// It records structural facts only, never source snippets or arbitrary strings.
Future<Map<String, dynamic>> projectIntelligence(
  Directory root, {
  List<String>? changes,
  String? focus,
  Map? designSpec,
  List? initialConventions,
}) async {
  final index = _Index(initialConventions == null);
  final pending = changes == null ? _gitChanges(root) : Future.value(changes);
  await index.scan(root);
  return index.report(await pending, focus, designSpec, initialConventions);
}

const _roots = ['lib', 'test', 'integration_test'];
const _maxFile = 384 * 1024;
const _maxBytes = 12 * 1024 * 1024;
const _maxFiles = 1600;
const _maxEntries = 6000;
const _maxChanges = 256;
final _path = RegExp(r'^[a-zA-Z0-9_/-][a-zA-Z0-9_./-]{0,199}$');
final _hexColor = RegExp(r'^0x[0-9a-fA-F]{8}$');

/// `[a-zA-Z_][a-zA-Z0-9_]{0,63}`, asked about nearly every token.
bool _isIdentifier(String name) {
  if (name.isEmpty || name.length > 64) return false;
  for (var i = 0; i < name.length; i++) {
    final c = name.codeUnitAt(i);
    final letter = (c | 32) >= 97 && (c | 32) <= 122 || c == 95;
    if (!letter && (i == 0 || c < 48 || c > 57)) return false;
  }
  return true;
}

final _generated = RegExp(
  r'(?:\.(?:g|freezed|gr|mocks|gen|config)\.dart|/app_localizations_[^/]+\.dart)$',
);

String? _relative(String input) {
  if (input.length > 250) return null;
  final path = p.posix.normalize(input.replaceAll('\\', '/'));
  if (!_path.hasMatch(path) ||
      path.startsWith('/') ||
      path.contains('/.') ||
      !_roots.any((dir) => path.startsWith('$dir/'))) {
    return null;
  }
  return path;
}

/// Bound both Git output and wait time. Use NUL separators, preserve both
/// sides of renames, and restrict results to this app in a monorepo.
Future<String?> _git(Directory root, List<String> args) async {
  Process? process;
  try {
    process = await Process.start('git', [
      '--no-optional-locks',
      '-c',
      'core.fsmonitor=false',
      ...args,
    ], workingDirectory: root.path);
    final bytes = BytesBuilder(copy: false);
    await Future.wait([
      process.stderr.drain<void>(),
      process.stdout.forEach((chunk) {
        if (bytes.length + chunk.length > 512 * 1024) {
          throw const FormatException();
        }
        bytes.add(chunk);
      }),
    ], eagerError: true).timeout(const Duration(seconds: 4));
    if (await process.exitCode.timeout(const Duration(seconds: 1)) != 0) {
      return null;
    }
    return utf8.decode(bytes.takeBytes());
  } on Exception {
    process?.kill();
    return null;
  }
}

Future<List<String>?> _gitChanges(Directory root) async {
  final (shown, log) = await (
    _git(root, ['rev-parse', '--show-prefix']),
    _git(root, [
      'status',
      '--porcelain=v1',
      '--no-renames',
      '--untracked-files=all',
      '-z',
      '--',
      '.',
    ]),
  ).wait;
  if (shown == null || log == null) return null;
  final prefix = shown.trimRight();
  return [
    for (final item in log.split('\x00'))
      if (item.length > 3 && item.startsWith(prefix, 3))
        item.substring(3 + prefix.length),
  ];
}

class _Source {
  _Source(this.path);
  final String path;
  final imports = <String>{};
  final symbols = <String>{};
  final screens = <String>{};
  bool hasFlutterUi = false;
  bool get isApp => path.startsWith('lib/');
  bool get isTest => !isApp && path.endsWith('_test.dart');
}

typedef _Json = Map<String, dynamic>;
typedef _Route = ({String path, String file, String at, String? screen});

class _Uses {
  int count = 0;
  final sites = <String, String>{};
  void add(String file, String at) {
    count++;
    sites.putIfAbsent(file, () => at);
  }

  _Json summary({String? focus}) {
    final folder = focus == null ? null : p.posix.dirname(focus);
    final here = sites[focus];
    final nearby = folder == null
        ? null
        : sites.entries
              .where((s) => s.key != focus && p.posix.dirname(s.key) == folder)
              .firstOrNull
              ?.value;
    return {
      'uses': count,
      'files': sites.length,
      'examples': <String>{
        ?here,
        ?nearby,
        ...sites.values.take(2),
      }.take(2).toList(),
      if (here != null || nearby != null)
        'scope': here != null ? 'file' : 'folder',
    };
  }
}

final _screen = RegExp(r'(?:Page|Screen|View|Shell)$');
final _widget = RegExp(
  r'(?:StatelessWidget|StatefulWidget|ConsumerWidget|HookWidget|InheritedWidget|GetView|Widget)$',
);
final _style = RegExp(
  r'(?:Theme|Colours?|Colors?|Styles?|Tokens?|Palette|Spacing|Spaces?|Insets|Radii|Radius|Sizes?|Dimensions?|Typography)$',
);
final _styleFile = RegExp(r'/(theme|styles?|design_system|tokens)/');
final _secret = RegExp(
  r'(?:password|secret|api_?key|credential|privatekey|access_?token|bearer|passphrase)',
  caseSensitive: false,
);
const _statePackages = {
  'flutter_riverpod': 'Riverpod',
  'hooks_riverpod': 'Riverpod',
  'riverpod': 'Riverpod',
  'riverpod_annotation': 'Riverpod',
  'provider': 'Provider',
  'flutter_bloc': 'Bloc',
  'bloc': 'Bloc',
  'get': 'GetX',
  'mobx': 'MobX',
  'flutter_mobx': 'MobX',
  'flutter_redux': 'Redux',
  'signals': 'Signals',
  'signals_flutter': 'Signals',
};
const _navigationPackages = {
  'go_router': 'go_router',
  'auto_route': 'auto_route',
  'beamer': 'beamer',
  'routemaster': 'routemaster',
  'fluro': 'fluro',
};

class _Index {
  _Index(this.learn);
  final bool learn;
  final conventions = _Conventions();
  final sources = <String, _Source>{};
  final state = <String, _Uses>{},
      navigation = <String, _Uses>{},
      uiLibraries = <String, _Uses>{},
      themes = <String, _Uses>{};
  final patterns = <String, int>{};
  final entrypoints = <String>[];
  final widgets = <_Json>[], tokens = <_Json>[];
  final calls = <String, _Uses>{};
  final names = <String, int>{};
  final samples = <String, Map<num, int>>{};
  final routes = <_Route>[];
  final warnings = <String>{};
  String? unmatched;
  String? package;
  bool partial = false;

  void incomplete(String reason) {
    partial = true;
    warnings.add(reason);
  }

  /// The size in bytes of what [read] last returned.
  int readBytes = 0;

  String? read(File file, int limit) {
    try {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final length = file.lengthSync();
      if (length > limit) {
        incomplete('Oversize sources skipped.');
        return null;
      }
      final handle = file.openSync();
      try {
        final bytes = handle.readSync(length + 1);
        if (bytes.length != length) throw const FormatException();
        readBytes = length;
        return utf8.decode(bytes);
      } finally {
        handle.closeSync();
      }
    } on Exception {
      incomplete('Unreadable or changing sources skipped.');
      return null;
    }
  }

  Future<void> scan(Directory root) async {
    final manifest = read(File(p.join(root.path, 'pubspec.yaml')), 256 * 1024);
    package = RegExp(
      r'''^name:[ \t]*["']?([a-zA-Z_][a-zA-Z0-9_]*)["']?[ \t]*(?:#.*)?$''',
      multiLine: true,
    ).firstMatch(manifest ?? '')?.group(1);
    if (package == null) {
      incomplete('Missing package name. Package imports cannot be linked.');
    }
    final dirs = Queue<String>.of(_roots);
    final files = <String>[];
    var entries = 0;
    while (dirs.isNotEmpty && entries < _maxEntries) {
      final dir = dirs.removeFirst();
      final folder = Directory(p.join(root.path, dir));
      final kind = FileSystemEntity.typeSync(folder.path, followLinks: false);
      if (kind == FileSystemEntityType.link) {
        incomplete('Linked source folders skipped.');
      }
      if (kind != FileSystemEntityType.directory) continue;
      try {
        await for (final item in folder.list(followLinks: false)) {
          if (++entries >= _maxEntries) {
            incomplete('Directory entry limit reached.');
            break;
          }
          final name = p.basename(item.path);
          if (name.startsWith('.') || name == 'build' || name == 'generated') {
            continue;
          }
          final path = _relative('$dir/$name');
          if (item is Link || path == null) {
            incomplete('Links or unsupported file names skipped.');
          } else if (item is Directory) {
            dirs.add(path);
          } else if (item is File &&
              name.endsWith('.dart') &&
              !_generated.hasMatch(path)) {
            files.add(path);
          }
        }
      } on FileSystemException {
        incomplete('A source folder could not be read.');
      }
    }
    files.sort();
    var budget = _maxBytes;
    for (final path in files) {
      if (sources.length >= _maxFiles || budget <= 0) {
        incomplete('Source index limit reached.');
        break;
      }
      final text = read(
        File(p.join(root.path, path)),
        budget < _maxFile ? budget : _maxFile,
      );
      if (text == null) continue;
      budget -= readBytes;
      final unit = _Source(path);
      sources[path] = unit;
      final words = _Lexer(text).scan();
      if (words == null) {
        incomplete('Unterminated or unusually dense Dart source skipped.');
        continue;
      }
      _FileIndex(this, unit, words).build();
    }
    if (!sources.values.any((unit) => unit.isApp)) {
      incomplete('No app source indexed.');
    }
  }

  void hit(Map<String, _Uses> counts, String name, String file, String at) {
    if (counts.length >= 16000 && !counts.containsKey(name)) {
      incomplete('Symbol limit reached.');
      return;
    }
    (counts[name] ??= _Uses()).add(file, at);
  }

  void sample(String category, String literal) {
    final value = num.tryParse(literal);
    if (value == null || !value.isFinite || value <= 0 || value > 128) return;
    final counts = samples[category] ??= {};
    if (counts.length < 128) counts[value] = (counts[value] ?? 0) + 1;
  }

  List<_Json> ranked(List<_Json> candidates, int limit) {
    int weight(_Json item) =>
        (item['files'] as int? ?? 0) * 10 + (item['uses'] as int? ?? 0);
    candidates.sort((a, b) {
      const locality = ['file', 'folder', null];
      final byScope = locality
          .indexOf(a['scope'])
          .compareTo(locality.indexOf(b['scope']));
      if (byScope != 0) return byScope;
      final order = weight(b).compareTo(weight(a));
      return order == 0 ? '${a['name']}'.compareTo('${b['name']}') : order;
    });
    return candidates.take(limit).toList();
  }

  List<_Json> summary(Map<String, _Uses> facts) => ranked([
    for (final entry in facts.entries)
      {'name': entry.key, ...entry.value.summary()},
  ], 5);

  _Json report(List<String>? changes, String? focus, Map? spec, List? initial) {
    final impact = _impact(this, changes, focus);
    final selected = impact['focus'] as List?;
    // An upcoming screen can still have siblings. Keep the impact report
    // explicit about the missing file and don't follow an untrusted path.
    final proposed = focus == null ? null : _relative(focus);
    final target = selected?.length == 1
        ? selected!.single as String
        : proposed != null &&
              proposed.startsWith('lib/') &&
              proposed.endsWith('.dart') &&
              proposed == focus?.replaceAll('\\', '/') &&
              !_generated.hasMatch(proposed)
        ? proposed
        : null;
    final rules =
        initial ??
        (focus != null && target == null
            ? const []
            : conventions.select(target, spec));
    if (conventions.truncated)
      warnings.add('Style sample limit reached. Conventions omitted.');
    final dirs = <String, int>{};
    final features = <String, int>{};
    for (final file in sources.keys.where((s) => s.startsWith('lib/'))) {
      final parts = file.split('/');
      if (parts.length > 2) dirs[parts[1]] = (dirs[parts[1]] ?? 0) + 1;
      if (parts.length > 3 && parts[1] == 'features') {
        features[parts[2]] = (features[parts[2]] ?? 0) + 1;
      }
    }
    final declared = <String>{};
    final ambiguous = {
      for (final w in widgets)
        if (!declared.add(w['name'])) w['name'],
    };
    if (ambiguous.isNotEmpty) {
      warnings.add('Duplicate component names excluded from reuse counts.');
    }
    if (state.isEmpty) warnings.add('State convention unknown.');
    if (uiLibraries.containsKey('package:material_ui/material_ui.dart')) {
      warnings.add(
        'Match the Material library imported by the app root in new dialogs and tests. '
        'Mixing material_ui and flutter/material.dart can break theme and localization lookup.',
      );
    }
    if (routes.isEmpty) {
      warnings.add('No literal named routes mapped. Check runtime navigation.');
    }
    if (tokens.isEmpty) warnings.add('No named static design tokens found.');
    if (routes.length > 12) warnings.add('Route examples limited to 12.');
    return {
      'architecture': {
        'files': sources.length,
        'entrypoints': entrypoints.take(4).toList(),
        'layout': Map.fromEntries(
          (dirs.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
              .take(10),
        ),
        'state': summary(state),
        'statePatterns': patterns,
        if (features.isNotEmpty)
          'features': Map.fromEntries(
            (features.entries.toList()
                  ..sort((a, b) => b.value.compareTo(a.value)))
                .take(8),
          ),
        'navigation': summary(navigation),
        'routes': [
          for (final r in routes.take(12))
            {'path': r.path, 'at': r.at, 'screen': ?r.screen},
        ],
      },
      'design': {
        'themes': summary(themes),
        if (rules.isNotEmpty) 'conventions': rules,
        if (uiLibraries.isNotEmpty) 'libraries': summary(uiLibraries),
        'components': ranked([
          for (final w in widgets.where((w) => !ambiguous.contains(w['name'])))
            if (calls[w['name']] case final use?)
              {...w, ...use.summary(focus: target)},
        ], 6),
        'tokens': ranked([
          for (final t in tokens) {...t, 'uses': names[t['name']] ?? 0},
        ], 10),
        'observed': {
          for (final category in samples.entries)
            category.key: [
              for (final sample
                  in (category.value.entries.toList()
                        ..sort((a, b) => b.value.compareTo(a.value)))
                      .take(5))
                {'value': sample.key, 'uses': sample.value},
            ],
        },
      },
      'impact': impact,
      'basis':
          'Static Dart declarations, imports and uses. Generated sources excluded.',
      'partial': partial,
      'warnings': warnings.toList(),
    };
  }
}

typedef _Word = ({String text, String? literal, int line});

/// Skip nested comments, raw and multiline strings and interpolation. Only
/// short non-interpolated literals can participate in a directive or route.
class _Lexer {
  _Lexer(this.source);
  final String source;
  int i = 0, line = 1;
  int get code => i < source.length ? source.codeUnitAt(i) : -1;
  void advance() {
    if (code == 10) line++;
    i++;
  }

  bool skipComment() {
    if (source.startsWith('//', i)) {
      final end = source.indexOf('\n', i + 2);
      i = end < 0 ? source.length : end;
      return true;
    }
    if (!source.startsWith('/*', i)) return false;
    i += 2;
    var depth = 1;
    while (depth != 0) {
      if (code < 0) throw const FormatException();
      if (source.startsWith('/*', i)) {
        i += 2;
        depth++;
      } else if (source.startsWith('*/', i)) {
        i += 2;
        depth--;
      } else {
        advance();
      }
    }
    return true;
  }

  bool get quoted => code == 34 || code == 39;
  bool get raw =>
      code == 114 &&
      i + 1 < source.length &&
      (source.codeUnitAt(i + 1) == 34 || source.codeUnitAt(i + 1) == 39);

  String? string(int depth) {
    if (depth > 12) throw const FormatException();
    final isRaw = raw;
    if (isRaw) i++;
    final quote = source[i];
    final delimiter = source.startsWith(quote * 3, i) ? quote * 3 : quote;
    i += delimiter.length;
    final start = i;
    var simple = true;
    while (code >= 0) {
      if (source.startsWith(delimiter, i)) {
        final value = simple && i - start <= 220
            ? source.substring(start, i)
            : null;
        i += delimiter.length;
        return value;
      }
      if (!isRaw && code == 92) {
        simple = false;
        i++;
        advance();
      } else if (!isRaw && code == 36 && source.startsWith(r'${', i)) {
        simple = false;
        i += 2;
        var braces = 1;
        while (code >= 0 && braces > 0) {
          if (quoted || raw) {
            string(depth + 1);
          } else if (code != 47 || !skipComment()) {
            if (code == 123) braces++;
            if (code == 125) braces--;
            advance();
          }
        }
      } else {
        advance();
      }
    }
    throw const FormatException();
  }

  int at(int i) => i < source.length ? source.codeUnitAt(i) : -1;

  static bool _digit(int c) => c >= 48 && c <= 57;
  static bool _letter(int c) =>
      (c | 32) >= 97 && (c | 32) <= 122 || c == 95 || c == 36;
  static bool _hex(int c) => _digit(c) || (c | 32) >= 97 && (c | 32) <= 102;

  /// Where the token starting at [i] ends: a name, a number, `=>` or one
  /// character. Scanned by hand: this runs for every token of the project.
  int _wordEnd() {
    final c = code;
    var end = i + 1;
    if (_letter(c)) {
      while (_letter(at(end)) || _digit(at(end))) {
        end++;
      }
    } else if (c == 48 && (at(end) | 32) == 120 && _hex(at(end + 1))) {
      end += 2;
      while (_hex(at(end))) {
        end++;
      }
    } else if (_digit(c)) {
      while (_digit(at(end))) {
        end++;
      }
      if (at(end) == 46 && _digit(at(end + 1))) {
        end += 2;
        while (_digit(at(end))) {
          end++;
        }
      }
    } else if (c == 61 && at(end) == 62) {
      end++;
    }
    return end;
  }

  List<_Word>? scan() {
    final out = <_Word>[];
    try {
      while (i < source.length) {
        // The Unicode line separators end a line and are no token either.
        if (code <= 32 || code == 0x2028 || code == 0x2029) {
          advance();
          continue;
        }
        if (code == 47 && skipComment()) continue;
        if (out.length >= 80000) return null;
        final start = line;
        if (quoted || raw) {
          out.add((text: '', literal: string(0), line: start));
        } else {
          final end = _wordEnd();
          out.add((text: source.substring(i, end), literal: null, line: start));
          i = end;
        }
      }
      return out;
    } on FormatException {
      return null;
    }
  }
}

class _FileIndex {
  _FileIndex(this.index, this.unit, this.words);
  final _Index index;
  final _Source unit;
  final List<_Word> words;
  String get path => unit.path;
  String w(int i) => i < 0 || i >= words.length ? '' : words[i].text;
  String? literal(int i) =>
      i < 0 || i >= words.length ? null : words[i].literal;
  String at(int i) => '$path:${words[i].line}';
  final closes = <int, int>{};
  final parents = <({int end, String path})>[];
  String? owner;
  int ownerEnd = -1;
  int depth = 0;

  void build() {
    var valid = true;
    final localTypes = <String>{};
    void unmatched(int i) {
      valid = false;
      index.unmatched ??= at(i);
      index.incomplete('Unmatched Dart delimiter at ${index.unmatched}.');
    }

    final stack = <int>[];
    for (var i = 0; i < words.length; i++) {
      final text = w(i);
      if (text == '(' || text == '{' || text == '[') stack.add(i);
      if (text == 'class' || text == 'typedef') localTypes.add(w(i + 1));
      if (text == ')' || text == '}' || text == ']') {
        if (stack.isEmpty) {
          unmatched(i);
          continue;
        }
        final opener = stack.removeLast();
        if (const {')': '(', ']': '[', '}': '{'}[text] != w(opener)) {
          unmatched(i);
        }
        closes[opener] = i;
      }
    }
    if (stack.isNotEmpty) unmatched(stack.first);
    for (var i = 0; i < words.length; i++) {
      final name = w(i);
      if (i > ownerEnd) owner = null;
      if (name == '{') depth++;
      if (name == '}') depth--;
      if ((name == 'import' || name == 'export' || name == 'part') &&
          depth == 0) {
        directive(i);
      }
      if (name == 'class' || name == 'enum' || name == 'mixin') declaration(i);
      if (depth == 0 &&
          w(i + 1) == '(' &&
          _isIdentifier(name) &&
          const {
            '{',
            '=>',
            'async',
            'sync',
          }.contains(w((closes[i + 1] ?? i) + 1))) {
        unit.symbols.add(name);
        if (name == 'main' && unit.isApp) index.entrypoints.add(at(i));
      }
      if (depth == 0 && (name == 'final' || name == 'const' || name == 'var')) {
        for (
          var j = i + 1;
          j < i + 10 && j < words.length && w(j) != ';';
          j++
        ) {
          if (w(j) == '=') {
            if (_isIdentifier(w(j - 1))) unit.symbols.add(w(j - 1));
            break;
          }
        }
      }
      if (!unit.isApp || name.isEmpty) continue;
      if ((name == 'ref' || name == 'context') &&
          w(i + 1) == '.' &&
          const {'watch', 'read', 'select', 'listen'}.contains(w(i + 2))) {
        final key = '$name.${w(i + 2)}';
        index.patterns[key] = (index.patterns[key] ?? 0) + 1;
      }
      if (const {
        'BlocBuilder',
        'BlocListener',
        'BlocProvider',
        'ChangeNotifierProvider',
        'ProviderScope',
        'ConsumerWidget',
        'ConsumerStatefulWidget',
      }.contains(name)) {
        index.patterns[name] = (index.patterns[name] ?? 0) + 1;
      }
      if (name == 'GoRoute' || name == 'GetPage') route(i);
      if ((name == 'MaterialApp' ||
              name == 'CupertinoApp' ||
              name == 'GetMaterialApp') &&
          w(i + 1) == '(') {
        home(i + 1);
      }
      if (name == 'routes' && w(i + 1) == ':' && w(i + 2) == '{') {
        namedRoutes(i + 2);
      }
      if (name == 'const' &&
          (depth == 0 || depth == 1 && w(i - 1) == 'static')) {
        token(i);
      }
      if (name == 'EdgeInsets' && w(i + 1) == '.') {
        if (w(i + 2) == 'all') index.sample('spacing', w(i + 4));
        if (w(i + 2) == 'symmetric' ||
            w(i + 2) == 'only' ||
            w(i + 2) == 'fromLTRB') {
          final close = closes[i + 3] ?? i;
          for (var j = i + 4; j < close && j < i + 22; j++) {
            if (w(j - 1) == ':' || w(i + 2) == 'fromLTRB') {
              index.sample('spacing', w(j));
            }
          }
        }
      }
      if (name == 'fontSize' && w(i + 1) == ':') {
        index.sample('fontSizes', w(i + 2));
      }
      if (name == 'BorderRadius' && w(i + 2) == 'circular') {
        index.sample('radii', w(i + 4));
      }
      if (name == 'setState' && w(i + 1) == '(' ||
          name == 'ChangeNotifier' ||
          name == 'ValueNotifier') {
        index.hit(index.state, name, path, at(i));
      }
      if (name == 'Navigator' ||
          name == 'AppNavigator' ||
          name == 'MaterialPageRoute') {
        index.hit(index.navigation, name, path, at(i));
      }
      if (const {
            'ThemeData',
            'ThemeExtension',
            'ColorScheme',
            'TextTheme',
            'CupertinoThemeData',
          }.contains(name) ||
          (name == 'Theme' && w(i + 2) == 'of')) {
        index.hit(
          index.themes,
          name == 'Theme' ? 'Theme.of' : name,
          path,
          at(i),
        );
      }
      if (!_isIdentifier(name)) continue;
      if (w(i + 1) == '.' && _isIdentifier(w(i + 2))) {
        final member = '$name.${w(i + 2)}';
        if (index.names.length < 30000 || index.names.containsKey(member)) {
          index.names[member] = (index.names[member] ?? 0) + 1;
        }
      }
      if (w(i + 1) != '=' &&
          w(i - 1) != '.' &&
          (index.names.length < 30000 || index.names.containsKey(name))) {
        index.names[name] = (index.names[name] ?? 0) + 1;
      }
      if (name.codeUnitAt(0) >= 65 &&
          name.codeUnitAt(0) <= 90 &&
          name != owner &&
          (w(i + 1) == '(' || w(i + 1) == '.' && w(i + 3) == '(')) {
        index.hit(index.calls, name, path, at(i));
        if (index.learn &&
            valid &&
            _roleWidgets.contains(name) &&
            !localTypes.contains(name))
          observe(i, name);
      }
    }
  }

  void directive(int start) {
    for (
      var j = start + 1;
      j < words.length && j < start + 80 && w(j) != ';';
      j++
    ) {
      var uri = literal(j);
      if (uri == null || !uri.endsWith('.dart')) continue;
      if (uri.startsWith('package:')) {
        final name = uri.substring(8).split('/').first;
        if (w(start) == 'import' &&
            const {
              'package:flutter/material.dart',
              'package:flutter/widgets.dart',
              'package:flutter/cupertino.dart',
              'package:material_ui/material_ui.dart',
            }.contains(uri))
          unit.hasFlutterUi = true;
        if (unit.isApp &&
            w(start) == 'import' &&
            const {
              'package:flutter/material.dart',
              'package:material_ui/material_ui.dart',
              'package:flutter/cupertino.dart',
              'package:fluent_ui/fluent_ui.dart',
              'package:macos_ui/macos_ui.dart',
              'package:shadcn_flutter/shadcn_flutter.dart',
              'package:shadcn_ui/shadcn_ui.dart',
            }.contains(uri)) {
          index.hit(index.uiLibraries, uri, path, at(start));
        }
        if (unit.isApp && _statePackages[name] != null) {
          index.hit(index.state, _statePackages[name]!, path, at(start));
        }
        if (unit.isApp && _navigationPackages[name] != null) {
          index.hit(
            index.navigation,
            _navigationPackages[name]!,
            path,
            at(start),
          );
        }
        if (name != index.package || !uri.startsWith('package:$name/')) {
          continue;
        }
        uri = 'lib/${uri.substring(9 + name.length)}';
      } else {
        uri = p.posix.join(p.posix.dirname(path), uri);
      }
      final resolved = _relative(uri);
      if (resolved != null) unit.imports.add(resolved);
    }
  }

  void declaration(int i) {
    final name = w(i + 1);
    if (!_isIdentifier(name)) return;
    unit.symbols.add(name);
    String? base;
    for (var j = i + 2; j < i + 40 && j < words.length && w(j) != ';'; j++) {
      if (w(j) == 'extends') base = w(j + 2) == '.' ? w(j + 3) : w(j + 1);
      if (w(j) != '{') continue;
      owner = name;
      ownerEnd = closes[j] ?? j;
      if (!unit.isApp ||
          base == null ||
          name.startsWith('_') ||
          !_widget.hasMatch(base)) {
        return;
      }
      if (_screen.hasMatch(name)) {
        unit.screens.add(name);
      } else if (!name.endsWith('App') && index.widgets.length < 4000) {
        index.widgets.add({'name': name, 'at': at(i)});
      }
      return;
    }
  }

  void token(int i) {
    if (!_styleFile.hasMatch(path) && !_style.hasMatch(owner ?? '')) return;
    final pos = w(i + 2) == '=' ? i + 1 : i + 2;
    final key = w(pos);
    if (w(pos + 1) != '=' ||
        !_isIdentifier(key) ||
        key.startsWith('_') ||
        _secret.hasMatch(key)) {
      return;
    }
    final value = w(pos + 2);
    final numVal = num.tryParse(value);
    Object? safe;
    if (numVal != null &&
        numVal >= 0 &&
        numVal <= 5000 &&
        const {';', ','}.contains(w(pos + 3))) {
      safe = numVal;
    } else if (value == 'Color' && _hexColor.hasMatch(w(pos + 4))) {
      safe = '#${w(pos + 4).substring(2).toUpperCase()}';
    } else if (value == 'Colors' &&
        w(pos + 3) == '.' &&
        _isIdentifier(w(pos + 4))) {
      safe = 'Colors.${w(pos + 4)}';
    }
    if (safe == null || index.tokens.length >= 4000) return;
    if (owner != null) unit.symbols.add('$owner.$key');
    index.tokens.add({
      'name': owner == null ? key : '$owner.$key',
      'at': at(pos),
      'value': safe,
    });
  }

  String? screen(int start, int end) {
    String? candidate;
    for (var j = start; j < end && j < start + 180; j++) {
      if (w(j) == 'routes' && w(j + 1) == ':') break;
      if (w(j + 1) == '(' && _isIdentifier(w(j)) && _screen.hasMatch(w(j))) {
        candidate = w(j);
      }
    }
    return candidate;
  }

  static final _segment = RegExp(r'^:?[A-Za-z_][A-Za-z0-9_-]{0,31}$');
  bool safeRoute(String? route) =>
      route != null &&
      route.isNotEmpty &&
      route.length <= 120 &&
      !route.contains('//') &&
      !_secret.hasMatch(route) &&
      route.split('/').every((s) => s.isEmpty || _segment.hasMatch(s));

  void route(int i) {
    final end = closes[i + 1];
    if (end == null || w(i + 1) != '(') return;
    while (parents.isNotEmpty && parents.last.end < i) {
      parents.removeLast();
    }
    for (var j = i + 2; j < end && j < i + 80; j++) {
      if (w(j) == 'routes') break;
      if (w(j) != (w(i) == 'GoRoute' ? 'path' : 'name') || w(j + 1) != ':') {
        continue;
      }
      var value = literal(j + 2);
      if (value != null &&
          !value.startsWith('/') &&
          parents.isNotEmpty &&
          parents.last.path.isNotEmpty &&
          safeRoute(value)) {
        value = p.posix.join(parents.last.path, value);
      }
      if (value == null ||
          !value.startsWith('/') ||
          !safeRoute(value) ||
          w(j + 3) != ',' && j + 3 != end) {
        parents.add((end: end, path: ''));
        index.incomplete('Some route paths are dynamic or unsupported.');
        return;
      }
      parents.add((end: end, path: value));
      addRoute(value, j, screen(j + 3, end));
      break;
    }
  }

  void home(int start) {
    final end = closes[start] ?? start;
    for (var j = start + 1; j < end; j++) {
      if (w(j) == 'home' && w(j + 1) == ':') {
        final first = w(j + 2) == 'const' ? j + 3 : j + 2;
        if (_screen.hasMatch(w(first)) &&
            _isIdentifier(w(first)) &&
            w(first + 1) == '(') {
          addRoute('/', j, w(first));
        } else {
          index.warnings.add(
            'Dynamic home widget. Confirm the initial screen at runtime.',
          );
        }
        break;
      }
      j = closes[j] ?? j;
    }
  }

  void namedRoutes(int start) {
    final end = closes[start] ?? start;
    for (var j = start + 1; j < end; j++) {
      if (closes[j] != null) {
        j = closes[j]!;
        continue;
      }
      final value = literal(j);
      if (value == null ||
          !value.startsWith('/') ||
          !safeRoute(value) ||
          w(j + 1) != ':') {
        continue;
      }
      var next = j + 2;
      while (next < end && w(next) != ',') {
        next = (closes[next] ?? next) + 1;
      }
      addRoute(value, j, screen(j + 2, next));
      j = next;
    }
  }

  void addRoute(String route, int i, String? target) {
    if (index.routes.length >= 512) {
      index.incomplete('Route index limit reached.');
      return;
    }
    index.routes.add((path: route, file: path, at: at(i), screen: target));
  }
}

/// Reverse dependencies include package imports, relative imports, barrel
/// exports and parts. Never infer coverage from unrelated filename fragments.
_Json _impact(_Index index, List<String>? changes, String? focus) {
  final sources = index.sources;
  final warnings = index.warnings;
  final reverse = <String, Set<String>>{};
  for (final source in sources.values) {
    for (final dependency in source.imports) {
      (reverse[dependency] ??= <String>{}).add(source.path);
    }
  }
  if (changes == null) {
    index.incomplete('Git status unavailable. Specify changes or focus.');
  }
  final changed = <String>{};
  var outside = 0;
  if (changes != null) {
    if (changes.length > _maxChanges) {
      index.incomplete('Changed paths limited to 256.');
    }
    for (final raw in changes.take(_maxChanges)) {
      final path = _relative(raw);
      if (path == null || !path.endsWith('.dart')) {
        outside++;
      } else if (sources.containsKey(path) || reverse.containsKey(path)) {
        changed.add(path);
      } else {
        index.incomplete('Some changed Dart files could not be mapped.');
      }
    }
  }
  if (outside > 0) {
    warnings.add(
      'Excluded $outside paths outside indexed Dart sources. Review build and asset changes separately.',
    );
  }
  final selected = <String>{};
  if (focus != null && focus.isNotEmpty) {
    final path = _relative(focus);
    if (path != null &&
        (sources.containsKey(path) || reverse.containsKey(path))) {
      selected.add(path);
    } else if (focus.length <= 129 && focus.split('.').every(_isIdentifier)) {
      for (final source in sources.values) {
        if (source.symbols.contains(focus)) selected.add(source.path);
      }
    }
    if (selected.isEmpty) {
      index.incomplete(
        'Requested focus did not match an indexed file or declaration.',
      );
    }
    if (selected.length > 1) {
      warnings.add('Focus is ambiguous. Showing potential matches.');
    }
  }

  final distance = <String, int>{};
  final via = <String, String>{};
  final seeds = {...selected, ...changed};
  final queue = Queue<String>.of(seeds);
  for (final seed in seeds) {
    distance[seed] = 0;
  }
  while (queue.isNotEmpty) {
    final file = queue.removeFirst();
    final d = distance[file]!;
    for (final importer in reverse[file] ?? const <String>{}) {
      if (distance.containsKey(importer)) continue;
      if (d >= 6) {
        index.incomplete('Dependency traversal stopped at six hops.');
        continue;
      }
      distance[importer] = d + 1;
      via[importer] = file;
      queue.add(importer);
    }
  }
  final expected = {
    for (final seed in seeds.where((f) => f.startsWith('lib/')))
      '${p.posix.basenameWithoutExtension(seed)}_test.dart',
  };
  final matching = <String>{};
  for (final source in sources.values) {
    if (source.isTest && expected.contains(p.posix.basename(source.path))) {
      matching.add(source.path);
      distance.putIfAbsent(source.path, () => 7);
    }
  }
  final priority = <String>{...selected};
  for (final path in distance.keys) {
    if (priority.contains(via[path])) priority.add(path);
  }
  final candidates = distance.keys.toList()
    ..sort((a, b) {
      int score(String f) =>
          (priority.contains(f) ? 0 : 100) +
          (matching.contains(f) && distance[f] != 7 ? 0 : 10) +
          distance[f]!;
      final cmp = score(a).compareTo(score(b));
      return cmp != 0 ? cmp : a.compareTo(b);
    });
  final tests = candidates.where((f) => sources[f]?.isTest == true).toList();
  final screens = candidates
      .where((f) => sources[f]?.screens.isNotEmpty == true)
      .toList();
  final types = {for (final f in screens) ...sources[f]!.screens};
  final direct = {
    for (final f in screens.where(seeds.contains)) ...sources[f]!.screens,
  };
  final routes = {
    for (final r in index.routes)
      if (direct.contains(r.screen)) r.path,
    for (final r in index.routes)
      if (seeds.contains(r.file) || types.contains(r.screen)) r.path,
  };
  final partial =
      index.partial || outside > 0 || tests.length > 8 || selected.length > 1;
  // Never let one covered edit hide another without a known test. A name
  // match alone is a suggestion, insufficient to narrow the test gate.
  final covered = <String>{...tests};
  var frontier = covered.toList();
  for (var hop = 0; hop < 6 && frontier.isNotEmpty; hop++) {
    frontier = [
      for (final source in frontier)
        for (final dependency in sources[source]?.imports ?? const <String>{})
          if (covered.add(dependency)) dependency,
    ];
  }
  final unknown = seeds.isEmpty || !covered.containsAll(seeds);
  if (seeds.isNotEmpty && unknown) {
    warnings.add('Some changes have no known test imports. Coverage unknown.');
  }
  if (tests.length > 8 || screens.length > 8 || routes.length > 10) {
    warnings.add('Showing ranked impact examples only.');
  }
  return {
    'partial': partial,
    'unknown': unknown,
    'changed': changed.take(12).toList(),
    if (selected.isNotEmpty) 'focus': selected.take(6).toList(),
    if (tests.length > 8) 'testCount': tests.length,
    'tests': tests.take(8).toList(),
    'screens': screens.take(8).toList(),
    'routes': routes.take(10).toList(),
    'reasons': {
      for (final file in [...tests.take(8), ...screens.take(8)])
        file: selected.contains(file)
            ? 'focus'
            : changed.contains(file)
            ? 'changed'
            : via[file] == null
            ? 'matching test filename only'
            : 'imports ${via[file]} (${distance[file]} hops)',
    },
    'status': seeds.isEmpty
        ? (index.partial || outside > 0 ? 'unknown' : 'no_changes')
        : partial
        ? 'partial'
        : unknown
        ? 'unknown'
        : 'estimated',
  };
}
