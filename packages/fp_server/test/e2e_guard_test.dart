import 'dart:async';

import 'package:test/test.dart';

import '../tool/e2e_test.dart' show FixtureGuard;

void main() {
  Future<Map> response(String text, {bool error = true}) => Future.value({
    'result': {
      'isError': error,
      'content': [
        {'text': text},
      ],
    },
  });

  test(
    'fatal fixture replies stop even retry loops, ordinary checks continue',
    () async {
      final guard = FixtureGuard();
      for (final reason in [
        'Not done: emulator-5554 is frozen: adb lists it, but nothing runs on it.',
        '[connectionLost] No running Flutter app found.',
        '[timeout] VM Service timed out. The app may be unresponsive.',
        'No answer from the app within the time limit: its VM service is connected but silent',
      ]) {
        await expectLater(
          guard.watch('audit', response(reason)),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'reason',
              contains(reason),
            ),
          ),
        );
        await guard.watch('get_debug_logs', response(reason, error: false));
      }
      await guard.watch('assert_widget', response('Not found'));
    },
  );

  test('a stopped process interrupts even a long integration check', () async {
    final guard = FixtureGuard();
    final pending = guard.watch(
      'generate_test',
      Completer<void>().future,
      limit: const Duration(minutes: 10),
    );
    guard.stop('app.stop');
    guard.stop('flutter run exited');
    await expectLater(
      pending,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'reason',
          contains('app.stop'),
        ),
      ),
    );
  });

  test('a long build still checks the original fixture VM', () async {
    final guard = FixtureGuard(
      deadline: const Duration(milliseconds: 10),
      probe: () async => throw TimeoutException('unreachable'),
    );
    await expectLater(
      guard.watch(
        'generate_test',
        Completer<void>().future,
        limit: const Duration(minutes: 10),
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'reason',
          contains('Fixture VM'),
        ),
      ),
    );
  });

  test('a silent live transport has a bounded deadline', () async {
    final guard = FixtureGuard(deadline: const Duration(milliseconds: 10));
    await expectLater(
      guard.watch('audit', Completer<void>().future),
      throwsA(
        isA<TimeoutException>().having(
          (e) => e.message,
          'operation',
          contains('audit'),
        ),
      ),
    );
  });
}
