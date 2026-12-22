import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

FrameTiming frame(int buildUs, int rasterUs, {int waitUs = 0}) => FrameTiming(
  vsyncStart: 0,
  buildStart: waitUs,
  buildFinish: waitUs + buildUs,
  rasterStart: waitUs + buildUs,
  rasterFinish: waitUs + buildUs + rasterUs,
  rasterFinishWallTime: waitUs + buildUs + rasterUs,
);

void main() {
  for (final rate in [60.0, 90.0, 120.0]) {
    test('$rate Hz separates UI/raster overruns from latency', () {
      final below = (1000000 / rate).floor();
      final above = below + 1;
      final result = FrameBudgetProfiler.profileForTesting([
        frame(below, below),
        frame(above, 1),
        frame(1, above),
        frame(above, above),
        frame(1, 1, waitUs: above),
        frame(1, 1),
      ], refreshRate: rate);
      expect(result['jankCount'], 3);
      expect(result['jankPercentage'], 50);
      expect(result['uiOverruns'], 2);
      expect(result['rasterOverruns'], 2);
      expect(result['highLatencyCount'], 5);
      expect(result.containsKey('effectiveFps'), isFalse);
    });
  }
  test(
    '9+10ms pipelined at 60 Hz increases latency without stage overruns',
    () {
      final metric = FrameBudgetProfiler.profileForTesting([
        frame(9000, 10000),
      ], refreshRate: 60);
      expect(metric['highLatencyCount'], 1);
      expect(metric['jankCount'], 0);
      expect(metric['p90FrameMs'], 19);
    },
  );
  test(
    'latency percentiles use nearest rank, no FPS guess on empty window',
    () {
      final metric = FrameBudgetProfiler.profileForTesting([
        for (int i = 1; i <= 10; ++i) frame(i * 1000, 1000),
      ], refreshRate: 90);
      expect(metric['p90FrameMs'], 10);
      expect(metric['p50FrameMs'], 6);
      expect(
        FrameBudgetProfiler.profileForTesting([], refreshRate: 60),
        isNot(contains('fps')),
      );
    },
  );
}
