import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/fixture.dart';
import 'package:flutterpilot_cli/src/smoke.dart';
import 'package:test/test.dart';

typedef Json = Map<String, dynamic>;
const _assert = {
  'tool': 'assert_widget',
  'arguments': {'text': 'Ready'},
};
const _tools = {
  'mock_http_response',
  'simulate_network',
  'set_app_settings',
  'execute_action_chain',
  'assert_widget',
  'tap_widget',
  'enter_text',
};
const _setup = {
  'settings': {
    'theme': 'dark',
    'textScale': 2,
    'locale': 'ar',
    'keyboardInset': 240,
  },
  'network': 'slow_3g',
  'mocks': [
    {'urlPattern': 'q=ap&', 'statusCode': 200, 'delayMs': 2500, 'body': '[]'},
    {'urlPattern': 'q=apple&', 'statusCode': 200, 'delayMs': 10, 'body': '[1]'},
  ],
};

class _Lab {
  final log = <({String tool, Json args})>[];
  McpAnswer? Function(String, Json)? replace;
  Future<McpAnswer> call(String name, Json args) async {
    log.add((tool: name, args: args));
    McpAnswer ok(Json data) => McpAnswer(false, jsonEncode(data), []);
    return replace?.call(name, args) ??
        switch (name) {
          'get_app_summary' => McpAnswer(false, '', [], {'connected': true}),
          'execute_action_chain' => McpAnswer(
            false,
            '',
            [
              [1, 2, 3],
            ],
            {
              'passed': true,
              'completedSteps': args['steps'].length,
              if (args['review'] == true)
                'review': {
                  'incomplete': false,
                  'findings': {'tapTargets': 2},
                },
            },
          ),
          'set_app_settings' => McpAnswer(false, '✓ applied', []),
          'simulate_network' => ok({
            'status': 'success',
            'condition': args['condition'] ?? 'normal',
            if (args['restore'] == true) 'restored': true,
          }),
          'mock_http_response' => ok({
            'status': 'success',
            if (args['clear'] == true) 'remaining': 0,
            'urlPattern': args['urlPattern'],
            'statusCode': args['statusCode'],
            'failsWith': args['error'],
          }),
          _ => throw UnsupportedError(name),
        };
  }

  Future<McpAnswer> run(Json body, {Set<String> tools = _tools}) =>
      runFixture(body, call: call, tools: () async => tools);

  Future<McpAnswer> phase(Json setup) => run({
    'cases': [
      {
        'name': 'test',
        ...setup,
        'steps': [_assert],
      },
    ],
  });
}

void main() {
  for (final example in ['converter', 'greeting']) {
    test(
      'shipped $example fixture runs both phases and resets overrides',
      () async {
        final doc = jsonDecode(
          File('../../docs/fixtures/$example.json').readAsStringSync(),
        );
        final lab = _Lab();
        final result = await lab.run(doc);
        expect(result.isError, isFalse, reason: result.text);
        expect(result.structured?['completed'], 2);
        if (example == 'converter') {
          expect(lab.log.last.args, {'theme': 'light'});
          expect(result.images, hasLength(2));
          expect(
            lab.log.map((c) => c.args),
            containsAll([
              {'restore': true},
              {'keyboardInset': 0},
              {'textScale': 0},
            ]),
          );
        } else {
          expect(
            lab.log
                .where((c) => c.tool == 'mock_http_response')
                .map((c) => c.args['statusCode']),
            [200, null, 201, null],
          );
        }
      },
    );
  }

  test('invalid setup in a later case causes zero calls', () async {
    for (final setup in <Json>[
      {'network': 'invalid'},
      {
        'settings': {'textScale': 15},
      },
      {
        'settings': {'theme': 'auto'},
      },
      {
        'mocks': [
          {'urlPattern': 'x', 'statusCode': 404, 'body': '{'},
        ],
      },
      {
        'mocks': [
          {'urlPattern': 'x', 'statusCode': 404},
          {'urlPattern': 'xy', 'statusCode': 200},
        ],
      },
      {
        'mocks': [
          {'urlPattern': 'x', 'statusCode': 404, 'error': 'timeout'},
        ],
      },
      {
        'steps': [
          {
            'tool': 'set_app_settings',
            'arguments': {'reset': true},
          },
          _assert,
        ],
      },
      {'steps': List.filled(33, _assert)},
      {'run': 'arbitrary'},
    ]) {
      final lab = _Lab();
      final result = await lab.run({
        'cases': [
          {
            'name': 'one',
            'steps': [_assert],
          },
          {
            'name': 'two',
            'steps': [_assert],
            ...setup,
          },
        ],
      });
      expect(result.isError, isTrue, reason: setup.toString());
      expect(lab.log, isEmpty);
    }
  });

  test('unsupported tool fails before any setup', () async {
    final lab = _Lab();
    final result = await lab.run({
      'cases': [
        {
          'name': 'test',
          ..._setup,
          'steps': [_assert],
        },
      ],
    }, tools: _tools.difference({'mock_http_response'}));
    expect(result.isError, isTrue);
    expect(lab.log.single.tool, 'get_app_summary');
  });

  test(
    'no-effect settings, failed mock replies and incomplete reviews fail closed',
    () async {
      for (final item in [
        'set_app_settings',
        'mock_http_response',
        'execute_action_chain',
      ]) {
        final lab = _Lab();
        var failed = false;
        lab.replace = (tool, args) {
          if (tool == item && !failed) {
            failed = true;
            return McpAnswer(false, '– ignored', [], {
              'passed': true,
              'completedSteps': 1,
              'review': {'incomplete': true},
            });
          }
          return null;
        };
        final result = await lab.phase({..._setup, 'review': true});
        expect(result.isError, isTrue);
        expect(lab.log.last.args, {'theme': 'light'});
        expect(result.structured?['cleanupFailures'], isEmpty);
        if (item != 'execute_action_chain')
          expect(
            lab.log.map((c) => c.tool),
            isNot(contains('execute_action_chain')),
          );
      }
    },
  );

  test(
    'chain failure unwinds all changes even after a failed cleanup and never retries a write',
    () async {
      final lab = _Lab();
      lab.replace = (name, args) {
        if (name == 'execute_action_chain') throw StateError('lost connection');
        if (args['urlPattern'] == 'q=apple&' && args['clear'] == true)
          return McpAnswer(true, 'failed', []);
        return null;
      };
      final result = await lab.phase({
        ..._setup,
        'retry': {
          'steps': [_assert],
        },
      });
      expect(result.isError, isTrue);
      expect(result.text, contains('Cleanup unconfirmed'));
      expect(
        lab.log.where((c) => c.tool == 'execute_action_chain'),
        hasLength(1),
      );
      expect(lab.log.reversed.take(7).map((c) => c.args), [
        {'theme': 'light'},
        {'textScale': 0},
        {'locale': 'system'},
        {'keyboardInset': 0},
        {'restore': true},
        {'urlPattern': 'q=ap&', 'clear': true},
        {'urlPattern': 'q=apple&', 'clear': true},
      ]);
    },
  );

  test(
    'a successful check cannot hide a missing network restoration',
    () async {
      final lab = _Lab();
      lab.replace = (name, args) => args['restore'] == true
          ? McpAnswer(false, '{"status":"success"}', [])
          : null;
      final result = await lab.phase({'network': 'offline'});
      expect(result.isError, isTrue);
      expect(result.structured?['completed'], 0);
      expect(result.structured?['cleanupFailures'], hasLength(1));
    },
  );
}
