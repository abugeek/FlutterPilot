import 'dart:io';

import 'package:path/path.dart' as path;

import 'source_span.dart';

typedef _FileEntry = ({
  String source,
  int mtimeMs,
  int size,
  bool settled,
  List<({String name, int width, String location})> widths,
  Map<String, String> classes,
});

/// Use the app's lib directory as the allowlist. A creation location from
/// the running app can never request an arbitrary file from the host.
class DesignReference {
  final _files = <String, String>{};
  final _widths = <({String name, int width, String location})>[];
  final _classLocations = <String, String>{};
  bool truncated = false;

  static final _cacheByRoot = <String, _RootFileCache>{};

  /// Reuses previously indexed files for [root] whose `(mtimeMs, size)` have
  /// not changed on disk, avoiding up to 3 MB of synchronous reads and regex
  /// scans on repeated `inspect_widget(reference: true)` / breakpoint calls.
  factory DesignReference.cached(String root) {
    final norm = path.normalize(root);
    final cache = _cacheByRoot.putIfAbsent(norm, _RootFileCache.new);
    if (_cacheByRoot.length > 8) {
      _cacheByRoot.remove(_cacheByRoot.keys.first);
    }
    return DesignReference._(root, cache);
  }

  DesignReference(String root) : this._(root, null);

  DesignReference._(String root, _RootFileCache? cache) {
    final lib = path.join(root, 'lib');
    if (FileSystemEntity.typeSync(lib, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    int bytes = 0, entries = 0;
    final seenNames = cache == null ? null : <String>{};
    try {
      for (final file in Directory(
        lib,
      ).listSync(recursive: true, followLinks: false)) {
        if (++entries > 3000 || _files.length >= 300) {
          truncated = true;
          break;
        }
        if (file is! File ||
            !file.path.endsWith('.dart') ||
            file.path.endsWith('.g.dart') ||
            file.path.endsWith('.freezed.dart')) {
          continue;
        }
        final stat = file.statSync();
        final size = stat.size;
        if (size > 192 * 1024 || bytes + size > 3 * 1024 * 1024) {
          truncated = true;
          continue;
        }
        bytes += size;
        final name = path.relative(file.path, from: root).replaceAll('\\', '/');
        seenNames?.add(name);
        final mtimeMs = stat.modified.millisecondsSinceEpoch;
        var entry = cache?.files[name];
        if (entry == null ||
            !entry.settled ||
            entry.mtimeMs != mtimeMs ||
            entry.size != size) {
          // File times can be whole seconds: a file changed again within the
          // same tick (16 → 24 keeps the size too) looks untouched, so one
          // read that soon after its last change is read again next time.
          final settled =
              DateTime.now().millisecondsSinceEpoch - mtimeMs > 2000;
          final source = file.readAsStringSync();
          final fileWidths = <({String name, int width, String location})>[];
          for (final m in _width.allMatches(source)) {
            final width = int.parse(m[2] ?? m[4]!);
            if (width < 240 || width > 3840) continue;
            fileWidths.add((
              name: m[1] ?? m[3]!,
              width: width,
              location: '$name:${_line(source, m.start)}',
            ));
          }
          final fileClasses = <String, String>{};
          for (final m in _classDecl.allMatches(source)) {
            final cls = m[1]!;
            fileClasses.putIfAbsent(
              cls,
              () => '$name:${_line(source, m.start)}',
            );
          }
          entry = (
            source: source,
            mtimeMs: mtimeMs,
            size: size,
            settled: settled,
            widths: fileWidths,
            classes: fileClasses,
          );
          if (cache != null) cache.files[name] = entry;
        }
        _files[name] = entry.source;
        for (final c in entry.classes.entries) {
          _classLocations.putIfAbsent(c.key, () => c.value);
        }
        if (_widths.length < 32) {
          for (final w in entry.widths) {
            if (_widths.length >= 32) {
              truncated = true;
              break;
            }
            _widths.add(w);
          }
        } else if (entry.widths.isNotEmpty) {
          truncated = true;
        }
      }
      if (cache != null && seenNames != null) {
        cache.files.removeWhere((k, _) => !seenNames.contains(k));
      }
    } on FileSystemException {
      truncated = true;
    }
  }

  static final _classDecl = RegExp(r'\bclass\s+([A-Za-z_]\w*)\b');
  static final _namePrefix = RegExp(r'[\w.]+');
  static final _layoutWidthRe = RegExp(r'\s+(\d+)×\d+\s+');
  static final _width = RegExp(
    r'\bconst\s+(?:(?:double|int|num)\s+)?(\w*(?:width|breakpoint|drawer|column)\w*)\s*=\s*(\d{3,4})(?:\.0)?\s*;'
    r'|\b(\w*width)\s*(?:<=?|>=?)\s*(\d{3,4})\b',
    caseSensitive: false,
  );
  static final _loc = RegExp(r'^(\w+) (lib/[^:]+\.dart):(\d+):(\d+)$');
  static final _signals = {
    'theme': RegExp(
      r'\b(?:(?:Theme|CupertinoTheme)\.of\(context\)(?:\.\w+)?|context\.(?:\w*[Tt]heme|tokens|colors|typography|spacing|palette)|\w+\.extension<\w+>)',
    ),
    'state': RegExp(
      r'\b(?:(?:ref|context)\.(?:watch|read|select|listen)(?:<\w+>|\(\w+)|(?:BlocBuilder|BlocConsumer|Consumer|Provider)\s*<\w+|\w*(?:Controller|Notifier|Bloc|Cubit|Provider))',
      caseSensitive: false,
    ),
    'variant': RegExp(
      r'\b(?:is\w*(?:Express|Compact|Dense|Large)|\w*(?:variant|style|density)\s*:\s*[\w.]+|\w*(?:Variant|Style)\.\w+)\b',
      caseSensitive: false,
    ),
  };

  static int _line(String source, int start) {
    var count = 1;
    for (var i = 0; i < start; i++) {
      if (source.codeUnitAt(i) == 10) count++;
    }
    return count;
  }

  /// Iterates lines `[startLine0 .. endLine0Exclusive)` of [text] without
  /// splitting the entire file into a `List<String>`.
  static void _forLineWindow(
    String text,
    int startLine0,
    int endLine0Exclusive,
    void Function(int line0, String line) visit,
  ) {
    var line0 = 0;
    var pos = 0;
    final len = text.length;
    while (pos <= len && line0 < endLine0Exclusive) {
      final nl = text.indexOf('\n', pos);
      final end = nl < 0 ? len : nl;
      if (line0 >= startLine0) {
        visit(line0, text.substring(pos, end));
      }
      if (nl < 0) break;
      pos = nl + 1;
      line0++;
    }
  }

  Map<String, dynamic> describe(Map data) {
    final source = data['source'];
    final ancestors = data['ancestors'];
    final calls = <Map<String, Object>>[];
    final hints = <String, Set<String>>{};
    for (final loc in [
      if (source is Map) '${source['type']} ${source['loc']}',
      if (ancestors is List) ...ancestors.take(12),
    ]) {
      final m = _loc.firstMatch('$loc'.replaceAll('\\', '/'));
      if (m == null) continue;
      final file = m[2]!;
      final text = _files[file];
      if (text == null) continue;
      final line = int.tryParse(m[3]!);
      final column = int.tryParse(m[4]!);
      if (line == null ||
          column == null ||
          line < 1 ||
          column < 1 ||
          column > text.length) {
        continue;
      }
      final span = constructorSpanAt(text, line, column);
      if (span == null) continue;
      final name = _namePrefix.matchAsPrefix(text, span.offset)?.group(0);
      if (name == null || name.split('.').first != m[1]) continue;
      final defined = _classLocations[m[1]!];
      if (calls.isEmpty || defined != null) {
        calls.add({
          'constructor': name,
          'example': '$file:$line',
          'parameters': span.namedArgs.take(12).toList(),
          'declarationCandidate': ?defined,
        });
      }
      final startLine0 = (line - 50) < 0 ? 0 : line - 50;
      _forLineWindow(text, startLine0, line + 50, (i, lineText) {
        if (lineText.trimLeft().startsWith('//')) return;
        for (final entry in _signals.entries) {
          final values = hints.putIfAbsent(entry.key, () => {});
          if (values.length >= 4) continue;
          final match = entry.value.firstMatch(lineText)?.group(0);
          if (match != null && match.length < 90) {
            values.add('$match · $file:${i + 1}');
          }
        }
      });
      if (calls.length == 3) break;
    }
    return {
      'calls': calls,
      'nearbyCandidates': {
        for (final e in hints.entries)
          if (e.value.isNotEmpty) e.key: e.value.toList(),
      },
      'widthCandidates': [
        for (final w in _widths.take(8)) '${w.name} ${w.width} · ${w.location}',
      ],
      'viewportInset': ?innerInset(data['layout']),
      if (truncated) 'partial': true,
      'note': calls.isEmpty
          ? 'No matching debug creation site. Check the build and source revision.'
          : 'Confirm source candidates and variants before reuse. A width constant may apply to an inner viewport.',
    };
  }

  /// Missing evidence differs from an observed zero inset.
  static int? innerInset(Object? layout) {
    if (layout is! List) return null;
    int? outer, inner;
    for (final entry in layout.whereType<String>()) {
      final width = _layoutWidthRe.firstMatch(entry)?[1];
      if (width == null) continue;
      outer = int.parse(width);
      if (entry.startsWith('Viewport ')) inner ??= outer;
    }
    return inner != null && outer != null && outer >= inner
        ? outer - inner
        : null;
  }

  List<int> suggestedWidths(int inset) {
    final values = <int>{
      for (final w in _widths)
        w.width + (w.name.toLowerCase().contains('column') ? inset : 0),
    }.toList()..sort();
    return values.take(4).toList();
  }
}

class _RootFileCache {
  final files = <String, _FileEntry>{};
}

class BreakpointPlan {
  final List<String> keys;
  final List<String> viewports;
  final int inset;
  BreakpointPlan._(this.keys, this.viewports, this.inset);

  static List<String> probeKeys(Map options) {
    final keys = options['keys'] ?? [];
    if (keys is! List ||
        keys.length > 4 ||
        keys.any((k) => k is! String || k.trim().isEmpty || k.length > 128)) {
      throw const FormatException('Supply up to four widget keys.');
    }
    return keys.cast<String>();
  }

  factory BreakpointPlan(
    Map options, {
    DesignReference? source,
    int? observedInset,
  }) {
    final keys = probeKeys(options);
    final inset =
        options['inset'] ??
        (options['widths'] == null ? observedInset : null) ??
        0;
    final height = options['height'] ?? 800;
    if (!options.keys.every(
          const {'widths', 'inset', 'height', 'keys'}.contains,
        ) ||
        inset is! int ||
        inset < 0 ||
        inset > 2048 ||
        height is! int ||
        height < 200 ||
        height > 4096) {
      throw const FormatException(
        'Use widths, keys, height (200–4096) and inset (0–2048) in dp.',
      );
    }
    final auto = options['widths'] == null;
    final widths = options['widths'] ?? source?.suggestedWidths(inset);
    if (widths is! List ||
        widths.isEmpty ||
        widths.length > 4 ||
        widths.any(
          (w) => w is! int || w < 201 || w + (auto ? 0 : inset) > 4095,
        )) {
      throw const FormatException(
        'Supply one to four breakpoint widths in dp (201–4095 including inset).',
      );
    }
    final sizes = <int>{
      for (final width in widths.cast<int>())
        for (final d in [-1, 0, 1]) width + d + (auto ? 0 : inset),
    }.toList()..sort();
    return BreakpointPlan._(keys, [
      for (final w in sizes) '${w}x$height',
    ], inset);
  }
}
