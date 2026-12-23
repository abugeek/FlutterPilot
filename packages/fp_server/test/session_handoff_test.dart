import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/verification_checkpoint.dart';
import 'package:fp_server/src/writer_lease.dart';
import 'package:test/test.dart';

import 'support/in_process_mcp_client.dart';

void main() {
  test(
    'two MCP servers hand off a verification without replaying its pending write',
    () async {
      // A minimal VM-service peer: send real JSON-RPC over a loopback socket
      // and count every attempted SDK mutation independently of MCP replies.
      final root = Directory.systemTemp.createTempSync('fp-handoff-');
      addTearDown(() => root.deleteSync(recursive: true));
      File('${root.path}/pubspec.yaml').writeAsStringSync(
        'name: fixture\ndependencies:\n  flutter:\n    sdk: flutter\n',
      );
      final mainFile = File('${root.path}/lib/main.dart')
        ..createSync(recursive: true);
      final source = mainFile.uri.toString();
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => http.close(force: true));
      final uri = 'ws://127.0.0.1:${http.port}/private-token=/ws';
      final started = DateTime.now().millisecondsSinceEpoch;
      final key = appInstanceKey(
        uri: uri,
        process: pid,
        started: started,
        platform: 'linux',
      );
      var changes = 0;
      var exits = 0;
      const isolate = {'id': 'isolates/1', 'name': 'main', 'number': '1'};
      http.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        await for (final raw in ws) {
          final msg = jsonDecode(raw as String);
          if (msg['method'] == 'ext.flutterpilot.simulateNetwork') changes++;
          if (msg['method'] == 'ext.flutter.exit') exits++;
          final result = switch (msg['method']) {
            'getVM' => {
              'type': 'VM',
              'pid': pid,
              'startTime': started,
              'operatingSystem': 'linux',
              'isolates': [
                {'type': '@Isolate', ...isolate},
              ],
            },
            'getIsolate' => {
              'type': 'Isolate',
              ...isolate,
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
          ws.add(
            jsonEncode({'jsonrpc': '2.0', 'id': msg['id'], 'result': result}),
          );
        }
      });
      Future<InProcessMcpClient> connect({bool observer = false}) async {
        final client = InProcessMcpClient();
        final server = FlutterPilotServer(
          projectRoot: root,
          observer: observer,
          callLog: false,
          staticTools: true,
          vmServiceUri: uri,
        );
        await server.start(transport: client.transport);
        addTearDown(client.close);
        addTearDown(server.stop);
        await client.initialize();
        for (var i = 0; i < 100; i++) {
          final status = await client.callTool('list_connected_devices', {
            'writer': 'status',
          });
          if (status['result']['isError'] != true) return client;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('No connection to fixture VM.');
      }

      Future<String> call(
        InProcessMcpClient client,
        String tool,
        Map<String, dynamic> args,
      ) async => InProcessMcpClient.textOf(await client.callTool(tool, args));
      final first = await connect();
      final second = await connect();
      final observer = await connect(observer: true);
      Future<void> expectLease(
        InProcessMcpClient client,
        String mode,
        String status,
      ) async {
        final response = await client.callTool('list_connected_devices', {
          'writer': mode,
        });
        final lease = InProcessMcpClient.structuredOf(response);
        expect(lease?['device'], 'default');
        expect(lease?['instance'], key);
        expect(lease?['writer'], status);
        expect(jsonEncode(response), isNot(contains('private-token')));
        expect(jsonEncode(response), isNot(contains('127.0.0.1')));
      }

      await expectLease(first, 'acquire', 'writer');
      await expectLease(first, 'status', 'writer');
      await expectLease(second, 'status', 'not held');
      await expectLease(observer, 'status', 'observer');
      final guarded = {'project': root.path, 'guardInstance': key};
      final preflight = await first.callTool('launch_app', guarded);
      final ready = InProcessMcpClient.structuredOf(preflight);
      expect(
        ready?['ready'],
        true,
        reason: InProcessMcpClient.textOf(preflight),
      );
      expect(ready?['instance'], key);
      expect(ready?['device'], 'linux');
      for (final refused in [
        {...guarded, 'guardInstance': '0' * 64, 'relaunch': true},
        {...guarded, 'device': 'linux', 'relaunch': true},
        {...guarded, 'project': '${root.path}/other', 'relaunch': true},
      ]) {
        final result = await first.callTool('launch_app', refused);
        expect(result['result']['isError'], true);
      }
      final wrongWriter = await second.callTool('launch_app', {
        ...guarded,
        'relaunch': true,
      });
      expect(wrongWriter['result']['isError'], true);
      expect(exits, 0);
      const change = {'condition': 'offline'};
      expect(
        await call(first, 'verify_feature', {
          'criteria': ['Sensitive criterion'],
        }),
        contains('Verifying'),
      );
      expect(
        await call(first, 'verify_feature', {'criterion': 1}),
        contains('Criterion 1'),
      );
      expect(
        await call(second, 'simulate_network', change),
        contains('Another agent'),
      );
      expect(changes, 0);
      await expectLease(first, 'release', 'not held');
      final checkpoint = VerificationCheckpoint(root, key);
      final id = checkpoint.begin(checkpoint.restore());
      expect(checkpoint.file.readAsStringSync(), isNot(contains('Sensitive')));
      expect(
        await call(second, 'simulate_network', change),
        contains('resume'),
      );
      expect(
        await call(second, 'verify_feature', {'resume': true}),
        contains(id),
      );
      await expectLease(second, 'status', 'writer');
      expect(
        await call(second, 'verify_feature', {'finish': true}),
        contains(id),
      );
      expect(await call(second, 'simulate_network', change), contains(id));
      expect(changes, 0);
      expect(
        await call(second, 'verify_feature', {
          'resolve': id,
          'outcome': 'not_applied',
        }),
        contains('No action replayed'),
      );
      expect(changes, 0);
      await call(second, 'simulate_network', change);
      expect(changes, 1);
      expect(
        await call(second, 'verify_feature', {'finish': true}),
        contains('INCOMPLETE'),
      );
      expect(checkpoint.exists, isFalse);
      await call(second, 'list_connected_devices', {'writer': 'release'});
      expect(
        await call(first, 'simulate_network', change),
        contains('finished elsewhere'),
      );
      expect(changes, 1);
    },
  );
}
