import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/error_inspector.dart';
import 'package:fp_sdk/src/source_locator.dart';
import 'package:fp_sdk/src/wait_error_watch.dart';

void main() {
  group('a long wait', () {
    late DateTime now;
    late WaitErrorWatch watch;
    void report(Object exception, {String library = 'widgets library'}) {
      final before = FlutterError.presentError;
      FlutterError.presentError = (_) {};
      FlutterError.reportError(
        FlutterErrorDetails(exception: exception, library: library),
      );
      FlutterError.presentError = before;
    }

    // initialize() takes over onError once and for all.
    final before = FlutterError.onError;
    setUpAll(ErrorInspector.initialize);
    tearDownAll(() => FlutterError.onError = before);

    setUp(() {
      now = DateTime(2026);
      report(StateError('from before the wait'));
      watch = WaitErrorWatch(enabled: true, now: () => now);
    });

    test('goes on without a new exception', () {
      expect(watch.reason(), isNull);
      now = now.add(const Duration(minutes: 1));
      expect(watch.reason(), isNull);
    });

    test('ends a moment after the app threw, naming the error', () {
      report(StateError('no folder'));
      expect(watch.reason(), isNull, reason: 'the app may recover');
      now = now.add(WaitErrorWatch.grace);
      expect(watch.reason(), contains('Bad state: no folder'));
    });

    test('goes on after an overflow or an image that did not load', () {
      report(
        FlutterError('A RenderFlex overflowed by 12 pixels on the right.'),
      );
      report(Exception('404'), library: 'image resource service');
      expect(watch.reason(), isNull);
      now = now.add(const Duration(minutes: 1));
      expect(watch.reason(), isNull);
    });

    test('goes on when not asked to stop', () {
      final other = WaitErrorWatch(enabled: false, now: () => now);
      report(StateError('no folder'));
      other.reason();
      now = now.add(const Duration(minutes: 1));
      expect(other.reason(), isNull);
    });
  });

  testWidgets('names the files that draw nothing on this screen', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Text('here')));
    // Created in this file, which has no lib/ in its path.
    const here = 'test/wait_error_watch_test.dart';
    expect(SourceLocator.notOnScreen([here, 'lib/settings.dart']), [
      'lib/settings.dart',
    ]);
  });
}
