import 'dart:async';

import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/operation_scheduler.dart';
import 'package:test/test.dart';

import 'support/in_process_mcp_client.dart';

void main() {
  test(
    'expired writes never start, and do not open the previous barrier',
    () async {
      final scheduler = OperationScheduler();
      final gate = Completer<void>();
      final first = scheduler.schedule(
        mutating: true,
        operation: () => gate.future,
      );
      final seen = <String>[];
      final expired = scheduler.schedule<void>(
        mutating: true,
        timeout: const Duration(milliseconds: 15),
        operation: () async => seen.add('expired'),
      );
      final last = scheduler.schedule<void>(
        mutating: true,
        operation: () async => seen.add('last'),
      );
      await expectLater(expired, throwsA(isA<TimeoutException>()));
      expect(seen, isEmpty);
      gate.complete();
      await Future.wait([first, last]);
      expect(seen, ['last']);
    },
  );

  test('cancellation covers queued reads and writes', () async {
    for (final mutating in [true, false]) {
      final scheduler = OperationScheduler();
      final gate = Completer<void>();
      final first = scheduler.schedule(
        mutating: true,
        operation: () => gate.future,
      );
      var cancelled = false;
      var sent = false;
      final action = scheduler.schedule<void>(
        mutating: mutating,
        deadline: OperationDeadline(null, cancelled: () => cancelled),
        operation: () async => sent = true,
      );
      cancelled = true;
      gate.complete();
      await expectLater(action, throwsA(isA<OperationCancelled>()));
      await first;
      expect(sent, isFalse);
    }
  });

  test('a slow connection lookup cannot dispatch after expiry', () async {
    final scheduler = OperationScheduler();
    final connection = Completer<void>();
    final budget = OperationDeadline(const Duration(milliseconds: 15));
    final action = scheduler.schedule<void>(
      mutating: true,
      deadline: budget,
      operation: () async {
        await connection.future;
        budget.check();
        budget.dispatched = true;
      },
    );
    await expectLater(action, throwsA(isA<TimeoutException>()));
    connection.complete();
    await Future<void>.delayed(Duration.zero);
    expect(budget.dispatched, isFalse);
  });

  test('a fleet duplicate is rejected before contacting any device', () async {
    final server = FlutterPilotServer(vmServiceUri: 'ws://localhost:8888');
    server.fleet.registerDevice('phone', 'ws://127.0.0.1:8001/a=/ws');
    final result = await server.callToolForTest('run_on_devices', {
      'devices': ['phone', 'phone'],
      'steps': [
        {
          'tool': 'tap_widget',
          'arguments': {'key': 'Save'},
        },
      ],
    });
    expect(result.isError, isTrue);
    expect(result.structuredContent?['status'], 'refused');
    expect(result.structuredContent?['reason'], contains('Duplicate device'));
  });

  test('a reload-only server reloads and changes nothing else', () async {
    final client = InProcessMcpClient();
    final server = FlutterPilotServer(
      callLog: false,
      reloadOnly: true,
      staticTools: true,
      debugInitialConnect: () async {},
    );
    await server.start(transport: client.transport);
    addTearDown(client.close);
    addTearDown(server.stop);
    await client.initialize();
    Future<String> call(String tool, Map<String, dynamic> args) async =>
        InProcessMcpClient.textOf(await client.callTool(tool, args));
    expect(
      await call('tap_widget', {'key': 'Save'}),
      contains('Observer mode'),
    );
    expect(await call('hot_reload', {}), isNot(contains('Observer mode')));
  });

  test(
    'MCP observer refuses writes, including nested actions and clears',
    () async {
      final client = InProcessMcpClient();
      final server = FlutterPilotServer(
        callLog: false,
        observer: true,
        staticTools: true,
        debugInitialConnect: () async {},
      );
      server.fleet.registerDevice('phone', 'ws://127.0.0.1:8001/a=/ws');
      server.fleet.registerDevice('tablet', 'ws://127.0.0.1:8002/b=/ws');
      await server.start(transport: client.transport);
      addTearDown(client.close);
      addTearDown(server.stop);
      await client.initialize();
      for (final (name, arguments) in <(String, Map<String, dynamic>)>[
        ('tap_widget', {'key': 'Save'}),
        ('get_debug_logs', {'clear': true}),
        ('profile_frame_budget', {'reset': true}),
        ('get_memory_details', {'route': '/home'}),
        ('wait_for', {'frames': 2}),
        ('audit_screen_health', {'keyboardInset': 340}),
        ('audit_screen_health', {'condition': 'largeText'}),
        ('audit_screen_health', {'condition': 'simulatedKeyboard'}),
        ('verify_feature', {'resume': true}),
        (
          'run_on_devices',
          {
            'steps': [
              {
                'tool': 'tap_widget',
                'arguments': {'key': 'Save'},
              },
            ],
          },
        ),
      ]) {
        final response = await client.callTool(name, arguments);
        expect(
          InProcessMcpClient.textOf(response),
          contains('Observer mode'),
          reason: name,
        );
      }
      final response = await client.callTool('get_debug_logs');
      expect(
        InProcessMcpClient.textOf(response),
        isNot(contains('Observer mode')),
      );
    },
  );
}
