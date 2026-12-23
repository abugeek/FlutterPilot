import 'dart:async';

import 'package:fp_server/fp_server.dart';
import 'package:test/test.dart';

import 'support/in_process_mcp_client.dart';

const _meta = {
  'io.modelcontextprotocol/protocolVersion': '2026-07-28',
  'io.modelcontextprotocol/clientCapabilities': <String, dynamic>{},
  'io.modelcontextprotocol/clientInfo': {'name': 'fp-test', 'version': '1'},
};

void main() {
  const summary = 'flutterpilot://app/summary';
  const error = 'flutterpilot://app/errors';
  late InProcessMcpClient client;
  late FlutterPilotServer server;
  setUp(() async {
    client = InProcessMcpClient();
    server = FlutterPilotServer(
      callLog: false,
      debugInitialConnect: () async {},
    );
    await server.start(transport: client.transport);
    addTearDown(client.close);
    addTearDown(server.stop);
  });

  Future<void> barrier() async {
    final reply = await client.request('tools/list', {'_meta': _meta});
    expect(reply['error'], isNull);
    expect(reply['result']['resultType'], 'complete');
  }

  Object? id(Map message) =>
      message['params']?['_meta']?['io.modelcontextprotocol/subscriptionId'];

  Future<void> listen(String requestId, Map<String, dynamic> filters) async {
    client.sendFrame({
      'jsonrpc': '2.0',
      'id': requestId,
      'method': 'subscriptions/listen',
      'params': {'_meta': _meta, 'notifications': filters},
    });
    await barrier();
    final ack = client.notifications.firstWhere((m) => id(m) == requestId);
    expect(ack['method'], 'notifications/subscriptions/acknowledged');
    expect(ack['params']['notifications'], filters);
  }

  test(
    'modern discovery, filtered streams, cancellation and cleanup',
    () async {
      final discover = await client.request('server/discover', {
        '_meta': _meta,
      });
      expect(discover['error'], isNull);
      final caps = discover['result']['capabilities'];
      expect(caps['resources'], {'listChanged': true, 'subscribe': true});
      expect(caps['tools']['listChanged'], isTrue);
      await listen('resources', {
        'resourceSubscriptions': [summary],
        'resourcesListChanged': true,
      });
      await listen('tools', {'toolsListChanged': true});
      expect(server.activeSubscriptionCount, 2);
      client.notifications.clear();

      await server.notifyResourceUpdatedForTest(error);
      await server.notifyResourceUpdatedForTest(summary);
      server.notifyResourceListChangedForTest();
      server.updateToolVisibility(hasSdk: false);
      await barrier();
      expect(
        client.notifications.map((n) => [id(n), n['method']]),
        unorderedEquals([
          ['resources', 'notifications/resources/updated'],
          ['resources', 'notifications/resources/list_changed'],
          ['tools', 'notifications/tools/list_changed'],
        ]),
      );
      expect(client.notifications.first['params']['uri'], summary);
      client.sendFrame({
        'jsonrpc': '2.0',
        'method': 'notifications/cancelled',
        'params': {'_meta': _meta, 'requestId': 'resources'},
      });
      await barrier();
      expect(server.activeSubscriptionCount, 1);
      client.notifications.clear();
      await server.notifyResourceUpdatedForTest(summary);
      server.updateToolVisibility(hasSdk: true);
      await barrier();
      expect(client.notifications.map(id), ['tools']);
      await server.stop();
      expect(server.activeSubscriptionCount, 0);
    },
  );

  test('legacy initialize still delivers untagged notifications', () async {
    final init = await client.initialize();
    expect(init['result']['protocolVersion'], '2025-11-25');
    await client.request('resources/subscribe', {'uri': summary});
    await server.notifyResourceUpdatedForTest(summary);
    await client.request('resources/unsubscribe', {'uri': summary});
    await server.notifyResourceUpdatedForTest(summary);
    await client.request('tools/list');
    final updates = client.notifications.where(
      (n) => n['method'] == 'notifications/resources/updated',
    );
    expect(updates.single['params']['uri'], summary);
    expect(id(updates.single), isNull);
    expect(server.activeSubscriptionCount, 0);
  });
}
