import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ai_overlay_manager.dart';
import 'package:fp_sdk/src/headless_flow.dart';
import 'package:fp_sdk/src/network_simulation_io.dart';
import 'package:fp_sdk/src/restart_store.dart';

void main() {
  test(
    'startup seeds one-shot mocks, scopes time and blocks unmatched HTTP',
    () async {
      final dir = Directory.systemTemp.createTempSync();
      final overlays = AiOverlayManager.enabled;
      final previous = HttpOverrides.current;
      addTearDown(() {
        AiOverlayManager.enabled = overlays;
        HttpOverrides.global = previous;
        dir.deleteSync(recursive: true);
      });
      final file = File('${dir.path}/flow.json')
        ..writeAsStringSync(
          '{"clock":"2026-01-01T12:00:00Z","httpMocks":[{"urlPattern":"feed"}]}',
        );
      late HttpClient client;
      startHeadlessFlow(file, () {
        expect(AiOverlayManager.enabled, isFalse);
        expect(clock.now(), DateTime.utc(2026, 1, 1, 12));
        expect(RestartStore.take('httpMocks'), [
          {'urlPattern': 'feed'},
        ]);
        expect(RestartStore.take('httpMocks'), isNull);
        // Even replacing the global override cannot disable a zone guard.
        installHttpOverrides();
        HttpOverrides.global = previous;
        client = HttpClient();
      });
      expect(HttpOverrides.current, same(previous));
      addTearDown(client.close);
      await expectLater(
        client.getUrl(Uri.parse('https://example.invalid/path?secret=1')),
        throwsA(isA<SocketException>()),
      );
      await expectLater(
        client.postUrl(Uri.parse('https://example.invalid/write')),
        throwsA(isA<SocketException>()),
      );
      expect(
        File('${file.path}.unmocked').readAsStringSync(),
        'example.invalid',
      );
    },
  );
}
