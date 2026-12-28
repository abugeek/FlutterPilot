import 'dart:convert';
import 'dart:io';
import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/explore_plan.dart';
import 'package:test/test.dart';

void main() {
  test(
    'state ignores volatile text and IDs and preserves structural changes',
    () {
      String state(
        String route,
        String text, {
        bool on = false,
        String type = 'Switch',
      }) => explorationState({
        'route': route,
        'shape': ['Scaffold', 'Row'],
        'controls': [
          {
            'type': type,
            'text': text,
            'state': on,
            'source': 'lib/list.dart:3',
          },
        ],
      });
      final initial = state('/items/123?clock=1', '10:32');
      expect(state('/items/987?clock=2', '10:33'), initial);
      expect(state('/items/987', '10:33', on: true), isNot(initial));
      expect(state('/items/987', '10:33', type: 'TextField'), isNot(initial));
      expect(state('/saved/987', '10:33'), isNot(initial));
    },
  );

  test(
    'minimize in size order including noncontiguous steps and launch alone',
    () {
      expect(shorterPaths([1, 2, 3]).toList(), [
        [],
        [1],
        [2],
        [3],
        [1, 2],
        [1, 3],
        [2, 3],
      ]);
      expect(shorterPaths([]), isEmpty);
    },
  );

  test(
    'replays accept only known assertions and restricted headless actions',
    () {
      final check = {
        'tool': 'assert_recovered',
        'arguments': {'kind': 'overflow'},
      };
      final resize = {
        'tool': 'set_app_settings',
        'arguments': {'windowSize': '844x390'},
      };
      final root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      final file = File('${root.path}/flow.json');
      HeadlessFlow read(List steps) {
        file.writeAsStringSync(jsonEncode({'steps': steps}));
        return HeadlessFlow.read(root, file);
      }

      expect(read([resize, check]).steps, [resize, check]);
      expect(
        () => read([
          {'tool': 'launch_app'},
          check,
        ]),
        throwsFormatException,
      );
      expect(
        () => read([
          {'tool': 'assert_recovered'},
        ]),
        throwsFormatException,
      );
      expect(
        () => read([
          {
            'tool': 'simulate_network',
            'arguments': {'condition': 'normal'},
          },
          check,
        ]),
        throwsFormatException,
      );
    },
  );
}
