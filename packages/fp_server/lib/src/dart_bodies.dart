/// UTF-16 ranges safe to omit from a flow dependency. Keep unknown
/// declarations in the digest and abandon the file on broken delimiters.
List<(int, int)>? dartBodies(String source) {
  if (source.startsWith('#!')) return null;
  final scanner = _Scanner(source);
  try {
    scanner.scan('', scope: _Scope.library);
    return scanner.spans;
  } on FormatException {
    return null;
  }
}

/// The string literals in [source] that its app can show, with '#' for each
/// interpolation. Skips comments, and literals with escapes like \n. Empty if
/// a delimiter is broken.
Set<String> dartStrings(String source) {
  final scanner = _Scanner(source);
  try {
    scanner.scan('');
    return scanner.strings;
  } on FormatException {
    return const {};
  }
}

enum _Scope { library, members, nested }

const _identifier = r'[a-zA-Z_$][a-zA-Z0-9_$]*';
final _variable = RegExp(r'\$[a-zA-Z_][a-zA-Z0-9_]*');
final _escape = RegExp('[a-z]');
final _word = RegExp('^$_identifier\$');
final _token = RegExp(
  r'''\s+|//[^\r\n]*|/\*|r?("{3}|'{3}|["'])|=>|'''
  '$_identifier|[^]',
);

class _Scanner {
  _Scanner(this.source);
  final String source;
  final spans = <(int, int)>[];
  final strings = <String>{};
  int offset = 0;

  bool take(String text) {
    if (!source.startsWith(text, offset)) return false;
    offset += text.length;
    return true;
  }

  void comment() {
    var depth = 1;
    while (depth > 0) {
      if (offset == source.length) throw const FormatException();
      if (take('/*')) {
        depth++;
      } else if (take('*/')) {
        depth--;
      } else {
        offset++;
      }
    }
  }

  void string(String opening, int depth) {
    final raw = opening.startsWith('r');
    final quote = raw ? opening.substring(1) : opening;
    var interpolated = false, plain = true;
    final text = StringBuffer();
    while (offset < source.length) {
      if (take(quote)) {
        if (plain) strings.add(text.toString());
        return;
      }
      if (!raw && take(r'${')) {
        interpolated = true;
        text.write('#');
        scan('}', depth: depth + 1);
      } else if (interpolated && source[offset] == '}') {
        // A missing opening brace can make interpolation end too early.
        throw const FormatException();
      } else {
        if (!raw && take(r'\')) {
          plain &= offset < source.length && !_escape.hasMatch(source[offset]);
        } else if (!raw && source[offset] == r'$') {
          if (_variable.matchAsPrefix(source, offset) case final name?) {
            offset = name.end;
            text.write('#');
            continue;
          }
        }
        if (offset == source.length ||
            (quote.length == 1 && '\r\n'.contains(source[offset]))) {
          break;
        }
        text.write(source[offset++]);
      }
    }
    throw const FormatException();
  }

  // Collapse each balanced group to its opening token. Only the library
  // and the immediate members of plain classes can contribute spans.
  void scan(String close, {_Scope scope = _Scope.nested, int depth = 0}) {
    if (depth > 128) throw const FormatException();
    final header = <String>[];
    int? expression;
    var end = 0;
    while (offset < source.length) {
      final start = offset;
      final match = _token.matchAsPrefix(source, start)!;
      offset = match.end;
      final t = match[0]!;
      if (t.startsWith('//') || t.trim().isEmpty) continue;
      if (t == '/*') {
        comment();
        continue;
      }
      if (t == close) {
        if (expression != null) throw const FormatException();
        return;
      }
      if (t == r'\' || ')]}'.contains(t)) throw const FormatException();
      final bracket = const {'(': ')', '[': ']', '{': '}'}[t];
      final isClass =
          scope == _Scope.library &&
          t == '{' &&
          header.contains('class') &&
          !header.contains('mixin') &&
          !header.contains('with') &&
          !header.contains('augment');
      if (bracket != null) {
        scan(
          bracket,
          scope: isClass ? _Scope.members : _Scope.nested,
          depth: depth + 1,
        );
      } else if (match[1] != null) {
        string(t, depth);
      }
      if (scope == _Scope.nested) continue;
      if (expression != null) {
        if (t == ';') {
          if (expression < 0) throw const FormatException();
          spans.add((expression, end));
          expression = null;
        } else {
          if (expression < 0) expression = start;
          end = offset;
        }
      } else if (t == '{' || t == ';') {
        if (t == '{' && !isClass && _typed(header, scope)) {
          spans.add((start, offset));
        }
        header.clear();
      } else if (t == '=>' && _typed(header, scope)) {
        expression = -1; // Wait for the first non-comment token.
        header.clear();
      } else {
        header.add(t);
      }
    }
    if (close.isNotEmpty || expression != null) throw const FormatException();
  }
}

// Match the entire header from the declaration boundary. In particular,
// modifiers, a getter keyword and a factory name are not return types.
bool _typed(List<String> tokens, _Scope scope) {
  var i = 0;
  String peek() => i < tokens.length ? tokens[i] : '';
  bool take(String token) {
    if (peek() != token) return false;
    i++;
    return true;
  }

  bool name() => _word.hasMatch(peek()) && take(peek());
  bool arguments() {
    if (!take('<')) return true;
    var depth = 1;
    while (depth > 0) {
      if (take('<')) {
        depth++;
      } else if (take('>')) {
        depth--;
      } else if (!name() && !take(',') && !take('.') && !take('?')) {
        return false;
      }
    }
    return true;
  }

  while (take('@')) {
    if (!name()) return false;
    while (take('.')) {
      if (!name()) return false;
    }
    take('(');
  }
  if (scope == _Scope.members) take('static');
  const modifiers = {
    'factory',
    'get',
    'set',
    'operator',
    'augment',
    'external',
    'abstract',
    'static',
    'const',
    'final',
    'var',
    'late',
    'new',
    'typedef',
  };
  if (modifiers.contains(peek())) return false;
  if (!name() || (take('.') && !name()) || !arguments()) return false;
  take('?');
  final getter = take('get');
  if (!getter) take('set');
  if (scope == _Scope.library && peek() == 'main') return false;
  if (!name() || (!getter && (!arguments() || !take('(')))) return false;
  if (take('async') || take('sync')) take('*');
  return i == tokens.length;
}
