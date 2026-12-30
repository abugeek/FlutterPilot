import 'dart:convert';
import 'dart:io';

import 'package:fp_server/fp_server.dart';
import 'package:test/test.dart';

void main() {
  test(
    'default discovery reports a linked flow even beside a regular case',
    () async {
      final root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      final flows = Directory('${root.path}/flutterpilot/flows')
        ..createSync(recursive: true);
      File('${flows.path}/valid.json').writeAsStringSync(
        '[{"tool":"assert_widget","arguments":{"text":"Ready"}}]',
      );
      Link('${flows.path}/linked.json').createSync('${root.path}/missing.json');
      await expectLater(
        runHeadlessFlows(root, 1, []),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'problem',
            contains('linked.json'),
          ),
        ),
      );
    },
    skip: Platform.isWindows,
  );

  test(
    'flow requires a check and only accepts startup state it can restore',
    () {
      final root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      final file = File('${root.path}/flow.json');
      HeadlessFlow read(Object value) {
        file.writeAsStringSync(jsonEncode(value));
        return HeadlessFlow.read(root, file);
      }

      final steps = [
        {
          'tool': 'assert_widget',
          'arguments': {'text': 'Saved'},
        },
      ];
      expect(read(steps).steps, steps);
      expect(read(steps).windowSize, '390x844');
      expect(
        read({'steps': steps, 'windowSize': '800 × 600'}).windowSize,
        '800x600',
      );
      for (final size in [null, 123, '0x90', '320x00', '9000x400', 'wide']) {
        expect(
          () => read({'steps': steps, 'windowSize': size}),
          throwsFormatException,
        );
      }
      expect(
        () => read([
          {'tool': 'tap_widget'},
        ]),
        throwsFormatException,
      );
      expect(
        () => read({'steps': steps, 'scenario': '../db'}),
        throwsFormatException,
      );
      expect(
        () => read({'steps': steps, 'clock': '2026-01-01'}),
        throwsFormatException,
      );
      final scenario = File('${root.path}/flutterpilot/scenarios/start.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"prefs":{"dark":true}}');
      final plan = {
        'steps': steps,
        'scenario': 'start',
        'clock': '2026-01-01T12:00:00Z',
      };
      expect(() => read(plan), throwsFormatException);
      for (final bad in [
        '{"mocks":[{"urlPattern":"/orders","status":503}]}',
        '{"mocks":[{"urlPattern":"/orders","statusCode":200.5}]}',
        '{"mocks":[{"urlPattern":"/orders","error":"timout"}]}',
        '{"channelMocks":[{"channel":"device","response":"no"}]}',
      ]) {
        scenario.writeAsStringSync(bad);
        expect(() => read(plan), throwsFormatException, reason: bad);
      }
      scenario.writeAsStringSync(
        '{"mocks":[{"urlPattern":"/orders","body":"[]"}]}',
      );
      expect(read(plan).seed, {
        'clock': plan['clock'],
        'httpMocks': [
          {'urlPattern': '/orders', 'body': '[]'},
        ],
        'channelMocks': [],
      });
    },
  );

  test('a caught state error names its cause and place', () {
    expect(
      caughtStateError(
        "FutureProvider<List<Item>>: AsyncError<List<Item>>(error: type 'Null' "
        "is not a subtype of type 'int' in type cast, stackTrace: "
        '#0      new Item.fromJson (package:app/models/item.dart:37:21)\n'
        '#1      HnApi.item (package:h… (751 chars)',
      ),
      "type 'Null' is not a subtype of type 'int' in type cast "
      'at package:app/models/item.dart:37:21',
    );
    expect(caughtStateError('Provider<int>: 3 (int)'), isNull);
  });
}
