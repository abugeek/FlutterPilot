import 'dart:convert';
import 'dart:io';

import 'package:fp_server/fp_server.dart';
import 'package:test/test.dart';

import 'support/in_process_mcp_client.dart';

/// A hot restart from the terminal or the IDE replaces the app's isolate
/// behind the server's back.
void main() {
  late WebSocket socket;
  late int current;
  late List<int> taps;
  late InProcessMcpClient client;

  Map<String, Object?> isolate(int n) => {
    'id': 'isolates/$n',
    'name': 'main',
    'number': '$n',
  };

  void restart({required bool announced}) {
    final old = current++;
    if (!announced) return;
    for (final (kind, n) in [('IsolateExit', old), ('IsolateStart', current)]) {
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'method': 'streamNotify',
          'params': {
            'streamId': 'Isolate',
            'event': {
              'type': 'Event',
              'kind': kind,
              'timestamp': 0,
              'isolate': {'type': '@Isolate', ...isolate(n)},
            },
          },
        }),
      );
    }
  }

  setUp(() async {
    current = 1;
    taps = [];
    final root = Directory.systemTemp.createTempSync('fp-restart-');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/pubspec.yaml').writeAsStringSync(
      'name: fixture\ndependencies:\n  flutter:\n    sdk: flutter\n',
    );
    final source = (File(
      '${root.path}/lib/main.dart',
    )..createSync(recursive: true)).uri.toString();
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => http.close(force: true));
    http.listen((request) async {
      final ws = socket = await WebSocketTransformer.upgrade(request);
      await for (final raw in ws) {
        final msg = jsonDecode(raw as String) as Map;
        final target = (msg['params'] as Map?)?['isolateId'];
        final method = msg['method'];
        final Map<String, Object?> result;
        if (target != null && target != 'isolates/$current') {
          result = {
            'type': 'Sentinel',
            'kind': 'Collected',
            'valueAsString': '<collected>',
          };
        } else {
          if (method == 'ext.flutterpilot.simulateNetwork') taps.add(current);
          result = switch (method) {
            'getVM' => {
              'type': 'VM',
              'pid': pid,
              'startTime': 1,
              'operatingSystem': 'linux',
              'isolates': [
                {'type': '@Isolate', ...isolate(current)},
              ],
            },
            'getIsolate' => {
              'type': 'Isolate',
              ...isolate(current),
              'rootLib': {
                'type': '@Library',
                'id': 'libraries/1',
                'uri': source,
              },
              'extensionRPCs': [
                'ext.flutter.exit',
                'ext.flutterpilot.simulateNetwork',
                'ext.flutterpilot.getAppSnapshot',
              ],
            },
            'getFlagList' => {'type': 'FlagList', 'flags': []},
            _ => {'type': 'Success'},
          };
        }
        ws.add(
          jsonEncode({'jsonrpc': '2.0', 'id': msg['id'], 'result': result}),
        );
      }
    });
    client = InProcessMcpClient();
    final server = FlutterPilotServer(
      projectRoot: root,
      callLog: false,
      staticTools: true,
      vmServiceUri: 'ws://127.0.0.1:${http.port}/token=/ws',
    );
    await server.start(transport: client.transport);
    addTearDown(client.close);
    addTearDown(server.stop);
    await client.initialize();
    for (var i = 0; i < 100; i++) {
      final status = await client.callTool('list_connected_devices', {
        'writer': 'status',
      });
      if (status['result']['isError'] != true) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('No connection to the fixture VM.');
  });

  Future<Map<String, dynamic>> act() =>
      client.callTool('simulate_network', {'condition': 'offline'});

  test('an action after an outside restart reaches the new isolate', () async {
    await act();
    expect(taps, [1]);
    restart(announced: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final after = await act();
    expect(
      after['result']['isError'],
      isNot(true),
      reason: InProcessMcpClient.textOf(after),
    );
    expect(taps, [1, 2]);
  });

  test(
    'an action caught by the restart is not resent, the next works',
    () async {
      await act();
      restart(announced: false);
      final caught = await act();
      expect(caught['result']['isError'], isTrue);
      expect(InProcessMcpClient.textOf(caught), contains('app restarted'));
      expect(taps, [1]);
      await act();
      expect(taps, [1, 2]);
    },
  );
}
