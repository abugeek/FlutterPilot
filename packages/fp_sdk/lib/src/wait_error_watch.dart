import 'error_inspector.dart';

/// Ends a long wait once the app has thrown: what is waited for rarely comes
/// after that, and a wait of a minute cost the agent the whole minute (four
/// such waits took 188 s in one project's log).
///
/// Only an exception does it, not an overflow or an image that failed to
/// load, and only [grace] after it: the app may recover (a retry, a fallback
/// screen). A wait of the default length has ended by then.
class WaitErrorWatch {
  WaitErrorWatch({required this.enabled, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final bool enabled;
  final DateTime Function() _now;
  final int _from = ErrorInspector.capturedCount;
  int _seen = ErrorInspector.capturedCount;
  DateTime? _threwAt;
  String? _error;

  static const grace = Duration(seconds: 4);

  /// Why to stop now, or null to go on.
  String? reason() {
    if (!enabled) return null;
    if (_threwAt == null && ErrorInspector.capturedCount != _seen) {
      _seen = ErrorInspector.capturedCount;
      _error = ErrorInspector.exceptionSince(_from);
      if (_error != null) _threwAt = _now();
    }
    final at = _threwAt;
    if (at == null || _now().difference(at) < grace) return null;
    return 'Stopped waiting ${grace.inSeconds} s after the app threw: '
        '$_error. Wait again if it can still recover.';
  }
}
