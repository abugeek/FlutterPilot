import 'dart:async';

import 'package:fp_server/src/phone_state.dart';
import 'package:fp_server/src/vm_watch.dart';
import 'package:test/test.dart';

// Field case: an emulator froze when the computer ran out of memory. Its
// connection stayed open, and get_app_summary never returned.
void main() {
  const short = Duration(milliseconds: 20);

  Future<String?> watch(
    Future<String> call,
    Future<Object?>? Function() ping, {
    String tool = 'get_app_summary',
  }) => whileVmAnswers(tool, call, ping: ping, every: short, patience: short);

  Future<String> later(int ms) =>
      Future.delayed(Duration(milliseconds: ms), () => 'done');

  test(
    'a responsive VM cannot hide an isolate that keeps missing pings',
    () async {
      final action = Completer<String>();
      var pings = 0;
      final reply = await whileIsolateAnswers(
        action.future,
        ping: () {
          pings++;
          return Completer<void>().future;
        },
        rendering: () async => false,
        every: short,
        patience: short,
      );
      expect(reply, isNull);
      expect(pings, 3);
      action.complete('late');
      expect(
        await whileIsolateAnswers(
          later(120),
          ping: () async => true,
          rendering: () async => false,
          every: short,
          patience: short,
        ),
        'done',
      );
    },
  );

  test(
    'changing framework stacks keep a slow frame under the normal deadline',
    () async {
      final action = Completer<String>();
      final result = await whileIsolateAnswers(
        action.future,
        ping: () => Completer<void>().future,
        rendering: () async {
          scheduleMicrotask(() => action.complete('painted'));
          return true;
        },
        every: short,
        patience: short,
      );
      expect(result, 'painted');
    },
  );

  test('a native call that also blocks the debugger is waited for', () async {
    final silent = Completer<Never>().future;
    expect(
      await whileIsolateAnswers(
        later(400),
        ping: () => silent,
        rendering: () => silent,
        every: short,
        patience: short,
      ),
      'done',
    );
  });

  test('a moment between two native calls is not a loop', () async {
    final silent = Completer<Never>().future;
    var stacks = 0;
    expect(
      await whileIsolateAnswers(
        later(600),
        ping: () => silent,
        rendering: () => stacks++ == 0 ? Future.value(false) : silent,
        every: short,
        patience: short,
      ),
      'done',
    );
    expect(stacks, greaterThan(1));
  });

  test('a VM that stops answering ends the call', () async {
    final never = Completer<String>().future;
    expect(await watch(never, () => Completer<void>().future), isNull);
  });

  test('a slow call on a VM that answers is left alone', () async {
    expect(await watch(later(200), () async => 1), 'done');
    // One late answer is not silence.
    var pings = 0;
    expect(
      await watch(
        later(200),
        () => pings++ == 0 ? Completer<void>().future : Future.value(1),
      ),
      'done',
    );
    // Nothing to ask, or the connection closed.
    expect(await watch(later(100), () => null), 'done');
    expect(await watch(later(100), () async => throw StateError('')), 'done');
  });

  test('a heap walk may hold the VM up', () async {
    final silent = Completer<void>().future;
    expect(
      await watch(later(150), () => silent, tool: 'get_memory_details'),
      'done',
    );
  });

  test('an error of the call stays its error', () {
    expect(
      watch(Future.error(StateError('x')), () async => 1),
      throwsStateError,
    );
  });

  test('a frozen emulator is told from a sleeping phone', () {
    expect(PhoneState.frozen('emulator-5554').fix, contains('start it again'));
    expect(PhoneState.frozen('R5CX').fix, contains('Restart the phone'));
  });
}
