import 'dart:convert';
import 'dart:io';

/// One line per tool call an agent made, in the app's `.dart_tool`, for
/// `flutterpilot stats`: which tools are called, how long they take, how
/// they fail and what follows what. The findings that shaped launch_app and
/// wait_for's response came from reading agent transcripts by hand; this
/// keeps the same numbers for any project.
///
/// A second kind of line, one per session whenever the listed set changes
/// ([recordListed]), records the tool names the session was offered, so stats
/// can name what was available but never called.
///
/// Only the tool's name, time, size and a failure's kind are kept: no
/// arguments, no result text, nothing the app showed.
class CallLog {
  CallLog(this.file, {this.maxBytes = 2 * 1024 * 1024});

  /// Relative to the app folder.
  static const path = '.dart_tool/flutterpilot_calls.jsonl';

  /// The log in [root], or null when it has no `.dart_tool` (not a Dart
  /// project: nothing is created there).
  static CallLog? inProject(Directory root) =>
      Directory('${root.path}/.dart_tool').existsSync()
      ? CallLog(File('${root.path}/$path'))
      : null;

  final File file;
  final int maxBytes;

  /// One server process is one session: pairs of calls don't span two.
  final int session = pid;

  void record(
    String tool, {
    required int ms,
    required bool isError,
    required int chars,
    int? bytes,
    bool repeat = false,
    int? firstVerifiedMs,
    String? error,
    Map<String, int>? timings,
    String? platform,
    DateTime? at,
  }) {
    try {
      if (file.existsSync() && file.lengthSync() > maxBytes) _trim();
      final record = {
        't': (at ?? DateTime.now()).toUtc().toIso8601String(),
        's': session,
        'tool': tool,
        'ms': ms,
        'chars': chars,
        'bytes': ?bytes,
        if (repeat) 'repeat': true,
        'firstVerifiedMs': ?firstVerifiedMs,
        'timingsUs': ?timings,
        'platform': ?platform,
        if (isError) 'err': failureKind(error ?? ''),
      };
      file.writeAsStringSync('${jsonEncode(record)}\n', mode: FileMode.append);
    } catch (_) {
      // A log that can't be written must never fail a tool call.
    }
  }

  /// One line when the set of tools a session is offered changes: the names
  /// alone, so `flutterpilot stats` can say what was listed but never called.
  /// No arguments, no app data, the same promise as a call line.
  void recordListed(Iterable<String> tools) {
    try {
      if (file.existsSync() && file.lengthSync() > maxBytes) _trim();
      file.writeAsStringSync(
        '${jsonEncode({'t': DateTime.now().toUtc().toIso8601String(), 's': session, 'listed': tools.toList()..sort()})}\n',
        mode: FileMode.append,
      );
    } catch (_) {
      // A log that can't be written must never fail a tool call.
    }
  }

  /// Keeps the newer half.
  void _trim() {
    final lines = file.readAsLinesSync();
    file.writeAsStringSync('${lines.sublist(lines.length ~/ 2).join('\n')}\n');
  }

  static final _quoted = RegExp('"[^"]*"|(?<![A-Za-z])\'[^\']*\'');
  static final _digits = RegExp(r'\d+');

  /// A failure's message as a kind: its first line, without what the app or
  /// the agent put in it (quoted text, numbers), at most 90 characters.
  /// `Widget not found matching: "Sign Out"` -> `Widget not found matching: "…"`.
  static String failureKind(String message) {
    final line = message
        .split('\n')
        .first
        .replaceAll(_quoted, '"…"')
        .replaceAll(_digits, 'N')
        .trim();
    return line.length > 90 ? '${line.substring(0, 90)}…' : line;
  }
}
