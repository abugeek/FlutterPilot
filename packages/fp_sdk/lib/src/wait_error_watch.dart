import 'dart:async';

import 'error_inspector.dart';
import 'state_history.dart';

/// Only the headless entrypoint owns the zone from before main. Without
/// that visibility an apparently idle app may be about to retry.
class WaitActivity {
  static final _timers = <Timer>{};
  static bool tracked = false;
  static bool untrackedRequest = false;

  static Timer _track(Timer timer) {
    tracked = true;
    if (_timers.length % 64 == 0) _timers.removeWhere((t) => !t.isActive);
    _timers.add(timer);
    return timer;
  }

  static final zone = ZoneSpecification(
    createTimer: (_, parent, zone, duration, callback) =>
        _track(parent.createTimer(zone, duration, callback)),
    createPeriodicTimer: (_, parent, zone, duration, callback) =>
        _track(parent.createPeriodicTimer(zone, duration, callback)),
  );

  // The SDK's own frame pump and wake lock cannot deliver a result.
  static void ignore(Timer timer) => _timers.remove(timer);

  static bool get busy =>
      !tracked || untrackedRequest || _timers.any((t) => t.isActive);
}

/// A missing selector alone says nothing about whether it can still
/// arrive. Require an actual error and an uninterrupted idle interval.
/// Call after checking for success, between polls (no poll timer active).
class WaitErrorWatch {
  WaitErrorWatch({
    required this.enabled,
    required this.busy,
    this.state,
    this.fresh = false,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final bool enabled;
  final bool Function() busy;
  final String? state;
  final bool fresh;
  final DateTime Function() _now;
  final int _from = ErrorInspector.capturedCount;
  DateTime? _idleSince;
  String? _error;
  String? stopped;

  static const grace = Duration(milliseconds: 250);

  String? reason() {
    if (!enabled) return null;
    final thrown = ErrorInspector.exceptionSince(fresh ? 0 : _from);
    final failed = StateHistory.failedProvider(state);
    final cause = thrown != null
        ? 'the app threw: $thrown'
        : failed != null
        ? 'Riverpod error in $failed'
        : null;
    if (cause == null || StateHistory.loading || busy()) {
      _idleSince = null;
      return null;
    }
    final now = _now();
    if (_error != cause) _idleSince = null;
    _error = cause;
    _idleSince ??= now;
    if (now.difference(_idleSince!) < grace) return null;
    return stopped =
        'Stopped waiting after $cause. No pending work observed. '
        'Wait again if it can still recover.';
  }
}
