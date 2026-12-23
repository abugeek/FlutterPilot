import 'dart:convert';

import 'package:crypto/crypto.dart';

/// One target and one screen per device, in memory. Never keep the user's
/// labels. Only deterministic selector failures qualify, never a timeout.
class FailureGuard {
  final _clock = Stopwatch();
  String? _signature;
  String? _lastArgsJson;
  int _failures = 0;
  void reset() {
    _failures = 0;
    _signature = null;
    _lastArgsJson = null;
    _clock.stop();
  }

  bool get watching =>
      _failures > 0 && _clock.elapsed < const Duration(seconds: 30);

  /// True only when a third identical failure could actually block — avoids
  /// fetching interactive elements after a single failure or on a new target.
  bool mayBlockFor(Map args) =>
      watching &&
      _failures >= 2 &&
      (_lastArgsJson == null || jsonEncode(args) == _lastArgsJson);

  static String? signature(Map args, Map? screen) {
    if (screen?['elements'] is! List || screen?['route'] == null) return null;
    return sha256
        .convert(
          utf8.encode(jsonEncode([args, screen!['route'], screen['elements']])),
        )
        .toString();
  }

  bool blocked(String? value) =>
      watching && _failures >= 2 && value != null && value == _signature;

  bool failed(String? value, {Map? args}) {
    if (value == null) {
      reset();
      return false;
    }
    final repeated = watching && value == _signature;
    _failures = repeated ? _failures + 1 : 1;
    _signature = value;
    _lastArgsJson = args == null ? null : jsonEncode(args);
    _clock
      ..reset()
      ..start();
    return repeated;
  }
}
