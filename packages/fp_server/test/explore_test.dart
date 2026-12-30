import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/explore_plan.dart';
import 'package:test/test.dart';

void main() {
  test('assert only new destination copy and use stable tab labels', () {
    final initial = {'Library'};
    final shown = {
      'labels': [
        'Library',
        'Today',
        'July 12',
        'No results 0',
        'ID abc',
        'user@example.org',
        'token=secret',
        'Last updated just now',
        'Edit profile',
        'Privacy settings',
        'Language preferences',
        'Unrelated',
      ],
    };
    expect(journeyContent(initial, shown), [
      'Edit profile',
      'Privacy settings',
      'Language preferences',
    ]);
    expect(journeyContent(initial, {...shown, 'loading': true}), isEmpty);
    expect(journeyContent(initial, {}), isEmpty);
    expect(journeyKey('Library Tab 2 of 4'), 'Library');
    expect(journeyKey('Order 721'), isNull);
    expect(journeyKey('bearer private'), isNull);
  });

  test('old or malformed HTTP markers never become URL patterns', () {
    expect(requestShapes('POST 2?,user.invalid,GET 3,POST 2?,GET 3/name'), {
      'POST 2?',
      'GET 3',
    });
  });

  test('bound reduction of deep journeys to one trial per step', () {
    expect(reductionCandidates([1, 2, 3, 4]).toList(), [
      [2, 3, 4],
      [1, 3, 4],
      [1, 2, 4],
      [1, 2, 3],
    ]);
  });

  test(
    'a setup error is inconclusive, never the confirmed-finding exit',
    () async {
      final empty = Directory.systemTemp.createTempSync();
      addTearDown(() => empty.deleteSync(recursive: true));
      final result = await Process.run(Platform.resolvedExecutable, [
        'bin/fp_server.dart',
        '-p',
        empty.path,
        '--flow-workers=1',
        '--explore-seconds=1',
        '--explore-seed=1',
      ]);
      expect(result.exitCode, 2, reason: result.stderr.toString());
      expect(result.stderr, contains('Exploration incomplete'));
    },
    // Compiles the server from source.
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('a slow first confirmation leaves the other worker available', () async {
    final gate = Completer<void>();
    var count = 0;
    await drainSearch(
      2,
      () => switch (count++) {
        0 => () => gate.future,
        1 => () async {},
        2 => () async => gate.complete(),
        _ => null,
      },
    ).timeout(const Duration(seconds: 1));
    expect(gate.isCompleted, isTrue);
  });

  test('field probes submit early and route reports omit credentials', () {
    expect(fieldPriority('sample', 'sample', submit: true), 0);
    expect(fieldPriority('x' * 1024, 'sample', submit: false), 0);
    expect(crawlRoute('/x?token=secret#pii'), '/x');
    expect(crawlRoute('/token=secret'), isNot(contains('secret')));
  });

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
      final swipe = {
        'tool': 'gesture_widget',
        'arguments': {'key': 'slider', 'gesture': 'swipe', 'direction': 'left'},
      };
      expect(read([swipe, check]).steps, [swipe, check]);
      for (final invalid in [
        {
          'tool': 'gesture_widget',
          'arguments': {
            'key': 'slider',
            'gesture': 'swipe',
            'direction': 'bad',
          },
        },

        {
          'tool': 'tap_widget',
          'arguments': {'key': 'Go', 'waitFor': 'Missing'},
        },
        {
          'tool': 'scroll_into_view',
          'arguments': {'fraction': 3},
        },
        {
          'tool': 'press_key',
          'arguments': {
            'key': 'enter',
            'modifiers': ['alt'],
          },
        },
      ]) {
        expect(() => read([invalid, check]), throwsFormatException);
      }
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
