import 'dart:async';

/// Per MCP request. Related callbacks (including a chain or a fleet) share a
/// trace. Parallel work can overlap, so these sums are not a breakdown of wall time.
class SessionTrace {
  static const _key = #fpStageTimings;
  static const _markers = #fpTraceMarkers;
  static Set<String>? get _flags => Zone.current[_markers] as Set<String>?;
  static void noteRepeat() => _flags?.add('repeat');
  static void notePass() => _flags?.add('pass');
  static bool get repeated => _flags?.contains('repeat') ?? false;
  static bool get passed => _flags?.contains('pass') ?? false;
  static const profiled = {
    'ext.flutterpilot.tapWidget',
    'ext.flutterpilot.enterText',
    'ext.flutterpilot.executeActionChain',
    'ext.flutterpilot.captureScreenshot',
    'ext.flutterpilot.assertWidgetVisible',
    'ext.flutterpilot.assertTextVisible',
    'ext.flutterpilot.assertWidgetCount',
    'ext.flutterpilot.assertWidgetEnabled',
    'ext.flutterpilot.assertWidgetDisabled',
  };
  static Map<String, int>? get current =>
      Zone.current[_key] as Map<String, int>?;

  static Future<T> run<T>(bool enabled, Future<T> Function() body) => enabled
      ? runZoned(
          body,
          zoneValues: {_key: <String, int>{}, _markers: <String>{}},
        )
      : body();

  static Future<T> time<T>(String stage, Future<T> Function() run) async {
    if (current == null) return run();
    final watch = Stopwatch()..start();
    try {
      return await run();
    } finally {
      add(stage, watch.elapsed);
    }
  }

  static void add(String stage, Duration elapsed) {
    current?.update(
      stage,
      (v) => v + elapsed.inMicroseconds,
      ifAbsent: () => elapsed.inMicroseconds,
    );
  }

  /// Discard unknown keys and non-numeric data from the app.
  static void collect(Object? raw) {
    if (raw is! Map) return;
    for (final key in const [
      'lookup',
      'dispatch',
      'settle',
      'quiet',
      'diff',
      'capture',
      'encode',
    ]) {
      final value = raw[key];
      if (value is int && value >= 0 && value < 3600000000) {
        add(key, Duration(microseconds: value));
      }
    }
  }
}
