import 'dart:async';

import 'package:fp_server/src/reload_probe.dart';
import 'package:fp_server/src/session_trace.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart';

class _Vm extends Mock implements VmService {}

void main() {
  const ping = 'ext.flutterpilot.ping';
  final pong = Response.parse({
    'type': 'Response',
    'errorCursor': {'stream': 3, 'count': 7},
  })!;

  test('a live SDK ping gets a fresh cursor without library lists', () async {
    final vm = _Vm();
    when(
      () => vm.callServiceExtension(ping, isolateId: 'ui'),
    ).thenAnswer((_) async => pong);
    final probe = await probeReload(vm, cachedSdkIsolate: 'ui');
    expect(probe.ready && probe.sdk == true, isTrue);
    expect(probe.cursor, (stream: 3, count: 7));
    verifyNever(vm.getVM);
    verifyNever(() => vm.getIsolate(any()));
  });

  test('an expired isolate is rediscovered even with a worker first', () async {
    final vm = _Vm();
    when(
      () => vm.callServiceExtension(ping, isolateId: 'old'),
    ).thenThrow(RPCError(ping, -32601, 'missing'));
    when(vm.getVM).thenAnswer(
      (_) async => VM(
        isolates: [
          IsolateRef(id: 'worker'),
          IsolateRef(id: 'new'),
        ],
      ),
    );
    when(() => vm.getIsolate('worker')).thenAnswer((_) async => Isolate());
    when(
      () => vm.getIsolate('new'),
    ).thenAnswer((_) async => Isolate(extensionRPCs: [ping]));
    when(
      () => vm.callServiceExtension(ping, isolateId: 'new'),
    ).thenAnswer((_) async => pong);
    final probe = await probeReload(vm, cachedSdkIsolate: 'old');
    expect(probe.isolateId, 'new');
    expect(probe.sdk, isTrue);
    expect(probe.cursor, (stream: 3, count: 7));
  });

  test('timeout refuses reload without a second ping', () async {
    final vm = _Vm();
    when(
      () => vm.callServiceExtension(ping, isolateId: 'ui'),
    ).thenThrow(TimeoutException('busy'));
    final probe = await probeReload(vm, cachedSdkIsolate: 'ui');
    expect(probe.ready, isFalse);
    verifyNever(vm.getVM);
  });

  test('failed reload stages are timed without swallowing errors', () async {
    await SessionTrace.run(true, () async {
      await expectLater(
        SessionTrace.time('flutter', () async => throw StateError('failed')),
        throwsStateError,
      );
      expect(SessionTrace.current!['flutter'], isNonNegative);
    });
  });
}
