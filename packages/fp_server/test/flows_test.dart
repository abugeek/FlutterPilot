import 'dart:convert';
import 'dart:io';

import 'package:fp_server/fp_server.dart';
import 'package:test/test.dart';

void main() {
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
}
