import 'redaction.dart';

/// Errors the app throws between two tool calls. An action's response counts
/// the errors up to the moment it is read; a failed request or a timer that
/// throws half a second later is in none, and an agent that moves on never
/// hears of it. The next response of any tool says so, once.
class LateErrors {
  final _pending = <String>[];
  var _lastText = '';

  /// Tools whose answer is about errors, or that start the app's code over.
  static const _covers = {'get_errors', 'hot_reload', 'launch_app'};

  static String _head(String exception) {
    final line = Redaction.text(exception.trim().split('\n').first.trim());
    return line.length > 100 ? '${line.substring(0, 100)}…' : line;
  }

  // Responses cut an exception at 100 characters and may escape its end.
  static bool _mentions(String text, String head) =>
      text.contains(head.length > 60 ? head.substring(0, 60) : head);

  /// The app threw [exception]. Its event can arrive just after the response
  /// that already reported it.
  void add(String exception) {
    final head = _head(exception);
    if (head.isEmpty || _mentions(_lastText, head)) return;
    _pending.add(head);
  }

  /// What to append to the response of [tool] that says [text], or null.
  String? after(String tool, String text) {
    _lastText = text;
    final errors = [
      for (final e in _pending)
        if (!_mentions(text, e)) e,
    ];
    _pending.clear();
    if (errors.isEmpty || _covers.contains(tool)) return null;
    return '⚠️ The app also threw ${errors.length} '
        'error${errors.length == 1 ? '' : 's'} after the last response: '
        '${errors.last} — get_errors shows where.';
  }
}
