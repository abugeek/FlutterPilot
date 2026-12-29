import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/error_inspector.dart';
import 'package:fp_sdk/src/source_locator.dart';
import 'package:fp_sdk/src/state_history.dart';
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
      watch = WaitErrorWatch(enabled: true, busy: () => false, now: () => now);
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

    test('a pending retry cancels an idle interval after a throw', () {
      var busy = false;
      final guarded = WaitErrorWatch(
        enabled: true,
        busy: () => busy,
        now: () => now,
      );
      report(StateError('retrying'));
      expect(guarded.reason(), isNull);
      busy = true;
      now = now.add(const Duration(seconds: 6));
      expect(guarded.reason(), isNull);
      busy = false;
      expect(guarded.reason(), isNull);
      now = now.add(WaitErrorWatch.grace);
      expect(guarded.reason(), contains('retrying'));
    });

    test('headless timers stay visible until fired or cancelled', () async {
      await runZoned(() async {
        final debounce = Timer(const Duration(seconds: 5), () {});
        final ticker = Timer.periodic(const Duration(seconds: 2), (_) {});
        expect(WaitActivity.busy, isTrue);
        debounce.cancel();
        expect(WaitActivity.busy, isTrue);
        ticker.cancel();
        await Future<void>.delayed(Duration.zero);
        expect(WaitActivity.busy, isFalse);
      }, zoneSpecification: WaitActivity.zone);
    });

    test(
      'only live provider failures count and a loading state vetoes them',
      () {
        addTearDown(StateHistory.reset);
        StateHistory.record('riverpod', 'other', 'AsyncError<int>(error: x)');
        expect(StateHistory.failedProvider(null), isNull);
        StateHistory.record('riverpod', 'feed', AsyncError<int>());
        expect(StateHistory.failedProvider('other'), isNull);
        expect(watch.reason(), isNull);
        now = now.add(WaitErrorWatch.grace);
        expect(watch.reason(), contains('feed'));
        StateHistory.record('riverpod', 'next', AsyncLoading<int>());
        expect(watch.reason(), isNull);
        StateHistory.disposed('riverpod', 'next');
        expect(watch.reason(), isNull);
        StateHistory.disposed('riverpod', 'feed');
        now = now.add(WaitErrorWatch.grace);
        expect(watch.reason(), isNull);
      },
    );
    test('a provider still loading vetoes even an uncaught error', () {
      addTearDown(StateHistory.reset);
      report(StateError('other'));
      StateHistory.record('riverpod', 'next', AsyncLoading<int>());
      expect(watch.reason(), isNull);
      now = now.add(const Duration(seconds: 6));
      expect(watch.reason(), isNull);
      StateHistory.disposed('riverpod', 'next');
      expect(watch.reason(), isNull);
      now = now.add(WaitErrorWatch.grace);
      expect(watch.reason(), contains('other'));
    });

    test('goes on when not asked to stop', () {
      final other = WaitErrorWatch(
        enabled: false,
        busy: () => false,
        now: () => now,
      );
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

class AsyncError<T> {}

class AsyncLoading<T> {}
