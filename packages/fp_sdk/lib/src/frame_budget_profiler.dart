import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'ring_buffer.dart';

/// Microsecond-precision frame timing and jank profiler for FlutterPilot.
///
/// Records frame metrics (build, raster, total span) over a rolling 120-frame
/// window using Flutter's native [WidgetsBinding.addTimingsCallback].
class FrameBudgetProfiler {
  static const int bufferSize = 120;
  static final RingBuffer<_Sample> _frameTimings = RingBuffer(bufferSize);
  static bool _installed = false;

  /// Whether the user can see the app (frames forced while hidden aren't).
  static bool get appVisible => _appVisible;

  /// One frame's time at the display's refresh rate.
  static double get frameBudgetMs => _frameBudgetMs;

  static bool get _appVisible {
    // inactive = visible but not focused (desktop) — frames still render.
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }

  static double _budget(double rate) =>
      1000.0 / (rate.isFinite && rate > 0 ? rate : 60.0);

  static double get _frameBudgetMs {
    try {
      final refreshRate =
          WidgetsBinding
              .instance
              .platformDispatcher
              .implicitView
              ?.display
              .refreshRate ??
          60.0;
      return _budget(refreshRate);
    } catch (_) {
      return 1000.0 / 60.0;
    }
  }

  /// Installs the frame timing listener. Safe to call multiple times.
  static void initialize() {
    if (_installed) return;
    _installed = true;

    try {
      WidgetsBinding.instance.addTimingsCallback(_onTimings);
    } catch (_) {}
  }

  static void _onTimings(List<FrameTiming> timings) {
    // Frames FlutterPilot forces while the window is hidden aren't what a
    // user sees; profiling them would report bogus jank.
    if (!_appVisible) return;
    final budget = _frameBudgetMs;
    for (final t in timings) {
      _frameTimings.add(_Sample(t, budget));
    }
  }

  @visibleForTesting
  static Map<String, dynamic> profileForTesting(
    List<FrameTiming> timings, {
    required double refreshRate,
  }) {
    final budget = _budget(refreshRate);
    return _summarize(
      [for (final t in timings) _Sample(t, budget)],
      budget,
      true,
    );
  }

  static Map<String, dynamic> getProfile() =>
      _summarize(_frameTimings.toList(), _frameBudgetMs, _appVisible);

  static Map<String, dynamic> _summarize(
    List<_Sample> frames,
    double budget,
    bool visible,
  ) {
    double round(double n) => double.parse(n.toStringAsFixed(2));
    if (frames.isEmpty) {
      return {
        'status': 'no_frames_recorded',
        'sampleCount': 0,
        if (!visible)
          'note':
              'App window is not visible, so frames are not profiled. '
              'Bring the app to the foreground to measure real frame times.',
        'frameBudgetMs': round(budget),
        'jankPercentage': 0.0,
      };
    }
    // The UI and raster threads can work on different frames at once.
    // A long vsync-to-raster span alone is evidence of latency, not jank.
    final count = frames.length;
    var ui = 0, raster = 0, jank = 0, latency = 0;
    var sumTotal = 0.0, sumBuild = 0.0, sumRaster = 0.0;
    final totals = <double>[];
    var mixed = false;
    for (final frame in frames) {
      final slowBuild = frame.buildMs > frame.budgetMs;
      final slowRaster = frame.rasterMs > frame.budgetMs;
      if (slowBuild) ui++;
      if (slowRaster) raster++;
      if (slowBuild || slowRaster) jank++;
      if (frame.totalMs > frame.budgetMs) latency++;
      if (frame.budgetMs != budget) mixed = true;
      sumTotal += frame.totalMs;
      sumBuild += frame.buildMs;
      sumRaster += frame.rasterMs;
      totals.add(frame.totalMs);
    }
    totals.sort();
    double percentile(double p) => round(totals[(count * p).ceil() - 1]);
    final notes = [
      if (!visible)
        'App window is not visible, so new frames are not profiled.',
      if (mixed)
        'Refresh rate changed. Each sample uses its own budget. The current budget is shown.',
    ];
    return {
      'sampleCount': count,
      'frameBudgetMs': round(budget),
      'jankCount': jank,
      'jankPercentage': (jank / count) * 100.0,
      'uiOverruns': ui,
      'rasterOverruns': raster,
      'highLatencyCount': latency,
      'avgFrameDurationMs': round(sumTotal / count),
      'avgBuildDurationMs': round(sumBuild / count),
      'avgRasterDurationMs': round(sumRaster / count),
      'p50FrameMs': percentile(.50),
      'p90FrameMs': percentile(.90),
      'p99FrameMs': percentile(.99),
      'worstFrameMs': round(totals.last),
      if (jank > 0)
        'diagnosis':
            '$jank of $count frames exceeded a stage budget '
            '(UI $ui, raster $raster). Check profile_action for the slow stages.'
      else if (latency > 0)
        'diagnosis':
            '$latency high-latency frames. Neither stage exceeded its budget.',
      if (notes.isNotEmpty) 'note': notes.join(' '),
    };
  }

  /// Clears recorded frame samples.
  static void clear() => _frameTimings.clear();
}

class _Sample {
  _Sample(FrameTiming t, this.budgetMs)
    : buildMs = t.buildDuration.inMicroseconds / 1000,
      rasterMs = t.rasterDuration.inMicroseconds / 1000,
      totalMs = t.totalSpan.inMicroseconds / 1000;

  final double budgetMs;
  final double buildMs;
  final double rasterMs;
  final double totalMs;
}
