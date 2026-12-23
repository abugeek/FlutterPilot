// Keep in step with packages/fp_sdk/lib/src/redaction.dart (the
// server can't import the Flutter SDK); both have the same tests.
/// Redaction shared by every place FlutterPilot hands app data to an agent
/// (logs, URLs, network logs): secrets an app prints or sends stay out of
/// tool results (security review, ROADMAP §8).
class Redaction {
  static const mask = '<redacted>';

  /// Names whose values are secrets: `password=…`, `"api_key": "…"`,
  /// `?token=…`.
  static final RegExp sensitiveName = RegExp(
    // Not "author", "passenger", "sessionCount".
    r'(passw(or)?d|passcode|passphrase|pwd|secret|token|api[_-]?key|'
    r'access[_-]?key|private[_-]?key|client[_-]?secret|authorization|'
    r'auth(?!or)|cookie|session[_-]?id|credential|jwt)',
    caseSensitive: false,
  );

  /// Short names that are secrets only as a word of their own: `pin`,
  /// `user_pin`, `cardCvv`, not "spin" or "pinned".
  static final _shortName = RegExp(
    r'(^|[._-])(pin|otp|cvv2?|cvc|PIN|OTP|CVV2?|CVC)([._-]?[Cc]ode)?$|'
    r'[a-z0-9](Pin|Otp|OTP|Cvv|CVV|Cvc|CVC)(Code)?$',
  );

  /// Whether the value called [name] must not be shown.
  static bool isSecret(String name) =>
      sensitiveName.hasMatch(name) || _shortName.hasMatch(name);

  static final _opens = RegExp(r'''([A-Za-z0-9_.-]+)["']?\s*[:=]\s*$''');
  static final _oneWord = RegExp(r'^((?:flutter:)?\s*)\S+\s*$');

  /// Whether [line] ends in a secret's name, its value left to the next line.
  static bool opensSecret(String line) {
    final name = _opens.firstMatch(line)?[1];
    return name != null && isSecret(name);
  }

  /// [text] for a log printed line by line: a lone word after a line that
  /// [opensSecret] is that secret.
  static String line(String line, {String? previous}) {
    final value = previous != null && opensSecret(previous)
        ? _oneWord.firstMatch(line)
        : null;
    return value == null ? text(line) : '${value[1]}$mask';
  }

  static final _pair = RegExp(
    // Not `https://`: a scheme is not a name.
    r'''(["']?)([A-Za-z0-9_.-]*?)\1(\s*[:=]\s*)(?!//)(["']?)([^\s&,;"'}\])]+)''',
  );
  static final _scheme = RegExp(
    r'\b(Bearer|Basic|Token)\s+[A-Za-z0-9._~+/=-]{6,}',
    caseSensitive: false,
  );
  static final _jwt = RegExp(
    r'\beyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]+',
  );

  /// [text] with credential values masked: `Bearer <token>`, JWTs, and the
  /// value of every `name=value` / `name: value` whose name looks secret
  /// (query strings included).
  static String text(String text) {
    if (text.isEmpty) return text;
    var out = text;
    // "Basic", one whitespace of any kind (a newline too) and 6 characters.
    if (out.length >= 12) {
      out = out.replaceAllMapped(_scheme, (m) => '${m[1]} $mask');
    }
    if (out.contains('eyJ')) {
      out = out.replaceAllMapped(_jwt, (_) => mask);
    }
    if (out.contains(':') || out.contains('=')) {
      out = out.replaceAllMapped(_pair, (m) {
        final name = m[2]!;
        if (name.isEmpty || !isSecret(name)) {
          // `Error: /login?token=…`: the value holds a pair of its own.
          final all = m[0]!, value = m[5]!;
          return value.contains(':') || value.contains('=')
              ? '${all.substring(0, all.length - value.length)}'
                    '${Redaction.text(value)}'
              : all;
        }
        return '${m[1]}$name${m[1]}${m[3]}${m[4]}$mask';
      });
    }
    return out;
  }
}

final _sqlLineComment = RegExp(r'--[^\n]*');
final _sqlBlockComment = RegExp(r'/\*.*?\*/', dotAll: true);
final _sqlSingleQuoted = RegExp(r"'(?:[^']|'')*'");
final _sqlDoubleQuoted = RegExp(r'"(?:[^"]|"")*"');
final _sqlBacktickQuoted = RegExp(r'`[^`]*`');
final _sqlBracketQuoted = RegExp(r'\[[^\]]*\]');
final _sqlWhitespace = RegExp(r'\s+');
final _sqlPragmaName = RegExp(r'^PRAGMA (?:\w+\.)?(\w+)');
final _sqlReadStart = RegExp(r'^(SELECT|WITH|EXPLAIN|VALUES)\b');
final _sqlWriteKeyword = RegExp(
  r'\b(INSERT|UPDATE|DELETE|CREATE|DROP|ALTER|ATTACH|DETACH|VACUUM|'
  r'REINDEX|ANALYZE|SAVEPOINT|RELEASE|BEGIN|COMMIT|ROLLBACK|INTO)\b|'
  r'\bREPLACE\b(?!\s*\()',
);

/// Read-only SQL for `exec_sql_query`: a statement that reads, and PRAGMAs
/// that only report. A prefix check is not enough: `WITH x AS (SELECT 1)
/// DELETE FROM t` starts with WITH, and `PRAGMA main.journal_mode=…` or
/// `PRAGMA user_version=5` write.
bool isReadOnlySqlStatement(String sql) {
  var s = sql
      .replaceAll(_sqlLineComment, ' ')
      .replaceAll(_sqlBlockComment, ' ')
      // String literals and quoted names may say anything.
      .replaceAll(_sqlSingleQuoted, "''")
      .replaceAll(_sqlDoubleQuoted, '""')
      .replaceAll(_sqlBacktickQuoted, '""')
      .replaceAll(_sqlBracketQuoted, '""')
      .trim();
  if (s.endsWith(';')) s = s.substring(0, s.length - 1).trim();
  if (s.isEmpty || s.contains(';')) return false;
  final upper = s.toUpperCase().replaceAll(_sqlWhitespace, ' ');
  if (upper.startsWith('PRAGMA ')) {
    if (upper.contains('=')) return false;
    final name = _sqlPragmaName.firstMatch(upper)?.group(1)?.toLowerCase();
    return name != null && _readPragmas.contains(name);
  }
  if (!_sqlReadStart.hasMatch(upper)) {
    return false;
  }
  // No writing statement anywhere (REPLACE( is the string function).
  return !_sqlWriteKeyword.hasMatch(upper);
}

/// PRAGMAs that only report (in their no-argument or `(table)` form).
const _readPragmas = {
  'table_info',
  'table_xinfo',
  'table_list',
  'index_list',
  'index_info',
  'index_xinfo',
  'foreign_key_list',
  'foreign_key_check',
  'database_list',
  'collation_list',
  'function_list',
  'module_list',
  'pragma_list',
  'compile_options',
  'user_version',
  'schema_version',
  'application_id',
  'page_count',
  'page_size',
  'freelist_count',
  'journal_mode',
  'encoding',
  'integrity_check',
  'quick_check',
  'foreign_keys',
  'data_version',
};
