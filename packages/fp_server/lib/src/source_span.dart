import 'dart:io';

/// The widget constructor call that starts at a creation location, found by
/// matching its parentheses in the source text.
///
/// Skips what can hide a parenthesis: `//` and `/* */` comments, strings in
/// every quote style (raw, triple), and `${…}` inside them.
///
/// [offset] and [end] are string indexes (UTF-16 code units) into the file's
/// text, end exclusive.
typedef ConstructorSpan = ({int offset, int end, List<String> namedArgs});

final _prefixRe = RegExp(
  r'(?:(?:return|yield)\s+|(?:(?:final|const|var)\s+)?[A-Za-z_$][\w$]*\s*[:=]\s*)',
);
final _headRe = RegExp(
  r'(?:const\s+|new\s+)?(?:[A-Za-z_$][\w$]*\.)*[A-Za-z_$][\w$]*(?:<[^()]*?>)?(?:\.[A-Za-z_$][\w$]*)?(?:<[^()]*?>)?\s*\(',
);
final _namedArgRe = RegExp(r'([A-Za-z_$][\w$]*)\s*:(?!:)');
final _typeHeadRe = RegExp(
  r'(?:const\s+|new\s+)?([A-Za-z_$][\w$]*)(?:\.[A-Za-z_$][\w$]*)?\s*\(',
);

/// The call starting at 1-based [line]:[column] of [source], or null when no
/// `Name(` / `Name.named(` / `Name<T>(` starts there or its parentheses
/// never close.
ConstructorSpan? constructorSpanAt(String source, int line, int column) {
  var offset = 0;
  for (var l = 1; l < line; l++) {
    final next = source.indexOf('\n', offset);
    if (next < 0) return null;
    offset = next + 1;
  }
  return _constructorSpanAtOffset(
    source,
    offset,
    offset + column - 1,
    column == 1,
  );
}

ConstructorSpan? _constructorSpanAtOffset(
  String source,
  int lineStart,
  int offset,
  bool atColOne,
) {
  if (offset < 0 || offset >= source.length) return null;

  // If column == 1, skip leading whitespace on the line
  if (atColOne) {
    while (offset < source.length &&
        (source.codeUnitAt(offset) == 32 || source.codeUnitAt(offset) == 9)) {
      offset++;
    }
    // If the line starts with 'return ', 'yield ', a declaration, or a named argument,
    // advance past it to the constructor call.
    final prefixMatch = _prefixRe.matchAsPrefix(source, offset);
    if (prefixMatch != null) {
      offset = prefixMatch.end;
    }
  } else {
    // If offset is inside an identifier, rewind to its start
    while (offset > lineStart && _identChar(source, offset - 1)) {
      offset--;
    }
  }

  // If offset is preceded by a dot (e.g. named constructor or library prefix),
  // rewind across the dot and the preceding identifier / type arguments.
  while (offset > lineStart &&
      (source.codeUnitAt(offset - 1) == 46 ||
          (offset >= lineStart + 1 && source.codeUnitAt(offset) == 46))) {
    if (source.codeUnitAt(offset) == 46) {
      offset--;
    }
    var prev = offset;
    if (prev > lineStart && source.codeUnitAt(prev - 1) == 46) prev--;
    while (prev > lineStart && _isSpaceUnit(source.codeUnitAt(prev - 1))) {
      prev--;
    }
    // Skip type arguments: e.g. List<T>.filled
    if (prev > lineStart && source.codeUnitAt(prev - 1) == 62) {
      var depth = 1;
      prev--;
      while (prev > lineStart && depth > 0) {
        final cu = source.codeUnitAt(prev - 1);
        if (cu == 62) depth++;
        if (cu == 60) depth--;
        prev--;
      }
    }
    if (prev > lineStart && _identChar(source, prev - 1)) {
      while (prev > lineStart && _identChar(source, prev - 1)) {
        prev--;
      }
      offset = prev;
    } else {
      break;
    }
  }

  // If preceded by 'const ' or 'new ', include it
  if (offset - lineStart >= 6 && source.startsWith('const ', offset - 6)) {
    offset -= 6;
  } else if (offset - lineStart >= 4 && source.startsWith('new ', offset - 4)) {
    offset -= 4;
  }

  final head = _headRe.matchAsPrefix(source, offset);
  if (head == null) return null;

  final named = <String>[];
  var depth = 0; // parentheses, brackets and braces of the call
  var i = head.end - 1;
  var argStart = true; // at the start of a top-level argument
  final len = source.length;
  while (i < len) {
    final cu = source.codeUnitAt(i);
    final nextCu = i + 1 < len ? source.codeUnitAt(i + 1) : -1;
    if (cu == 47 && nextCu == 47) {
      final eol = source.indexOf('\n', i);
      i = eol < 0 ? len : eol;
      continue;
    }
    if (cu == 47 && nextCu == 42) {
      final close = source.indexOf('*/', i + 2);
      if (close < 0) return null;
      i = close + 2;
      continue;
    }
    if (cu == 34 || cu == 39) {
      final after = _skipString(source, i);
      if (after == null) return null;
      i = after;
      argStart = false;
      continue;
    }
    if (cu == 114 &&
        (nextCu == 34 || nextCu == 39) &&
        !_identChar(source, i - 1)) {
      final after = _skipString(source, i + 1, raw: true);
      if (after == null) return null;
      i = after;
      continue;
    }
    if (cu == 40 || cu == 91 || cu == 123) {
      depth++;
      if (depth == 1) argStart = true;
    } else if (cu == 41 || cu == 93 || cu == 125) {
      depth--;
      if (depth == 0) {
        return (offset: offset, end: i + 1, namedArgs: named);
      }
    } else if (depth == 1 && cu == 44) {
      argStart = true;
    } else if (depth == 1 && argStart && _identStartUnit(cu)) {
      final m = _namedArgRe.matchAsPrefix(source, i);
      if (m != null) named.add(m.group(1)!);
      argStart = false;
    } else if (!_isSpaceUnit(cu)) {
      argStart = false;
    }
    i++;
  }
  return null;
}

/// Finds the innermost constructor call that strictly encloses [targetOffset]..[targetEnd].
ConstructorSpan? enclosingConstructorSpan(
  String source,
  int targetOffset,
  int targetEnd, {
  int? hintLine,
}) {
  // Walk backwards from targetOffset to find the closest constructor call
  // that encloses targetOffset..targetEnd, entering in O(1) via offset.
  var i = targetOffset - 1;
  while (i >= 0) {
    if (source.codeUnitAt(i) == 40) {
      final lineStart = source.lastIndexOf('\n', i) + 1;
      final span = _constructorSpanAtOffset(
        source,
        lineStart,
        i,
        i == lineStart,
      );
      if (span != null && span.offset < targetOffset && span.end >= targetEnd) {
        return span;
      }
    }
    i--;
  }
  return null;
}

/// The index just past the string literal opening at [start] (a quote).
int? _skipString(String s, int start, {bool raw = false}) {
  final q = s[start];
  final triple = s.startsWith(q * 3, start);
  final close = triple ? q * 3 : q;
  var i = start + close.length;
  while (i < s.length) {
    final c = s[i];
    if (!raw && c == r'\') {
      i += 2;
      continue;
    }
    if (!triple && c == '\n') return null;
    if (s.startsWith(close, i)) return i + close.length;
    if (!raw && c == r'$' && i + 1 < s.length && s[i + 1] == '{') {
      // Interpolation: code until the matching brace, strings and all.
      var depth = 1;
      i += 2;
      while (i < s.length && depth > 0) {
        final d = s[i];
        if (d == '"' || d == "'") {
          final after = _skipString(s, i);
          if (after == null) return null;
          i = after;
          continue;
        }
        if (d == '{') depth++;
        if (d == '}') depth--;
        i++;
      }
      continue;
    }
    i++;
  }
  return null;
}

bool _identStartUnit(int cu) =>
    (cu >= 65 && cu <= 90) || (cu >= 97 && cu <= 122) || cu == 95 || cu == 36;
bool _identCharUnit(int cu) => _identStartUnit(cu) || (cu >= 48 && cu <= 57);
bool _identChar(String s, int i) => i >= 0 && _identCharUnit(s.codeUnitAt(i));
bool _isSpaceUnit(int cu) => cu == 32 || cu == 10 || cu == 9 || cu == 13;

/// Result of finding a widget constructor call statically in Dart source files.
typedef AstMatchResult = ({
  String file,
  int line,
  int column,
  String? type,
  ConstructorSpan span,
  String snippet,
});

/// Searches [source] for a widget constructor containing [targetKey].
AstMatchResult? findWidgetConstructorInSource(
  String source,
  String targetKey, {
  String filePath = '',
}) {
  final escaped = RegExp.escape(targetKey);
  const q = '["\']';
  // Match key: ...Key('targetKey') / Key("targetKey") / ValueKey('targetKey') / ValueKey("targetKey")
  final keyPattern = RegExp(
    r'\bkey\s*:\s*(?:const\s+)?(?:[A-Za-z_$][\w$]*\.)?(?:Key|ValueKey)(?:<[^>]*>)?\s*\(\s*'
    '$q$escaped$q'
    r'\s*\)',
  );
  var match = keyPattern.firstMatch(source);
  if (match == null) {
    // Match raw Key('targetKey') or ValueKey('targetKey')
    final rawKeyPattern = RegExp(
      r'(?:const\s+)?(?:[A-Za-z_$][\w$]*\.)?(?:Key|ValueKey)(?:<[^>]*>)?\s*\(\s*'
      '$q$escaped$q'
      r'\s*\)',
    );
    match = rawKeyPattern.firstMatch(source);
  }
  if (match == null) {
    // Match Text('targetKey')
    final textPattern = RegExp(
      r'\bText\s*\(\s*'
      '$q$escaped$q'
      r'\s*[,)]',
    );
    match = textPattern.firstMatch(source);
  }
  if (match == null) return null;

  final targetOffset = match.start;
  final targetEnd = match.end;

  // Compute 1-based line of the match
  var matchLine = 1;
  var lastLineStart = 0;
  for (var i = 0; i < targetOffset; i++) {
    if (source.codeUnitAt(i) == 10) {
      matchLine++;
      lastLineStart = i + 1;
    }
  }

  // If the match is a Text widget itself and has no enclosing constructor we care about,
  // or if we find an enclosing constructor (like a button or tile) that wraps this Text/key
  final enclosing = enclosingConstructorSpan(
    source,
    targetOffset,
    targetEnd,
    hintLine: matchLine,
  );

  final span =
      enclosing ??
      (source.startsWith('Text', targetOffset)
          ? _constructorSpanAtOffset(
              source,
              lastLineStart,
              targetOffset,
              targetOffset == lastLineStart,
            )
          : null);
  if (span == null) return null;

  var spanLine = 1;
  var spanLineStart = 0;
  for (var i = 0; i < span.offset; i++) {
    if (source.codeUnitAt(i) == 10) {
      spanLine++;
      spanLineStart = i + 1;
    }
  }
  final spanCol = (span.offset - spanLineStart) + 1;

  final headMatch = _typeHeadRe.matchAsPrefix(source, span.offset);
  final type = headMatch?.group(1);

  return (
    file: filePath,
    line: spanLine,
    column: spanCol,
    type: type,
    span: span,
    snippet: source.substring(span.offset, span.end),
  );
}

/// Recursively scans Dart files in [dir] for a widget constructor matching [targetKey].
Future<AstMatchResult?> findWidgetConstructorInProject(
  Directory dir,
  String targetKey,
) async {
  if (!dir.existsSync()) return null;
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (entity.path.endsWith('.g.dart') ||
        entity.path.endsWith('.freezed.dart')) {
      continue;
    }
    try {
      final content = await entity.readAsString();
      if (!content.contains(targetKey)) continue;
      final result = findWidgetConstructorInSource(
        content,
        targetKey,
        filePath: entity.path,
      );
      if (result != null) return result;
    } catch (_) {}
  }
  return null;
}
