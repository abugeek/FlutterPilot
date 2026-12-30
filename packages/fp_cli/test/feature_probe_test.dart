import 'dart:convert';

import 'package:flutterpilot_cli/src/feature_probe.dart';
import 'package:flutterpilot_cli/src/smoke.dart';
import 'package:test/test.dart';

const _check = {
  'tool': 'assert_widget',
  'arguments': {'key': 'result', 'text': '9.81', 'exact': true},
};

const _tap = {
  'tool': 'tap_widget',
  'arguments': {'key': 'convert'},
};

const _profile = {
  'performance': {'minFrames': 40, 'maxJankPercent': 5},
};

FeaturePlan _plan([FeatureJson more = const {}]) => FeaturePlan({
  'id': 'convert',
  'brief': 'Convert and confirm the displayed value.',
  'cases': [
    {
      'name': 'decimal',
      'steps': [_check],
    },
  ],
  ...more,
});

McpAnswer _ok(
  FeatureJson facts, {
  String text = '',
  List<List<int>> images = const [],
}) => McpAnswer(false, text, images, facts);

McpAnswer _summary({
  bool connected = true,
  String build = 'debug',
  String device = 'default',
  String text = '',
  int errorCount = 0,
}) => _ok({
  'connected': connected,
  'errorCount': errorCount,
  if (connected) ...{
    'device': device,
    'platform': 'android',
    'route': '/convert',
    'buildMode': build,
  },
  'text': text,
}, text: text);

McpAnswer _errors(List<FeatureJson> errors) => _ok({
  'count': errors.length,
  'hasErrors': errors.isNotEmpty,
  'errors': errors,
});

McpAnswer _frames(FeatureJson data) => McpAnswer(
  false,
  'Frame Budget & Jank Profile:\n${jsonEncode(data)}\nProfile build.',
  [],
);

const _sample = {
  'sampleCount': 40,
  'frameBudgetMs': 8.33,
  'uiOverruns': 1,
  'rasterOverruns': 1,
  'highLatencyCount': 9,
  'jankCount': 2,
  'jankPercentage': 5.0,
};

McpAnswer _reference(String key) => McpAnswer(
  false,
  jsonEncode({
    'widget': {'key': key, 'type': 'Text'},
    'source': {'loc': 'lib/converter.dart:46:9', 'type': 'Text'},
    'style': {
      'text': [
        {'size': 18, 'weight': 600, 'text': 'Current draft'},
      ],
    },
    'reference': {
      'calls': [
        {
          'constructor': 'Text',
          'example': 'lib/converter.dart:46',
          'parameters': ['style'],
        },
      ],
      'nearbyCandidates': {},
      'widthCandidates': [],
    },
  }),
  [],
);

/// Responses mirror the structured verdicts the MCP server returns. Keep the
/// real fixture, visual review and response projection on the execution path.
class _Probe {
  final tools = {
    'list_connected_devices',
    'hot_reload',
    'profile_frame_budget',
    'execute_action_chain',
    'assert_widget',
    'tap_widget',
    'inspect_widget',
    'get_errors',
    'audit_screen_health',
    'simulate_network',
    'set_app_settings',
  };
  final log = <({String tool, FeatureJson args})>[];
  List<String> get names => log.map((e) => e.tool).toList();
  McpAnswer? Function(String, FeatureJson)? replace;
  String build = 'debug';
  FeatureJson counts = {
    'overflows': 0,
    'tapTargets': 0,
    'unlabeled': 0,
    'lowContrast': 0,
    'readingOrderJumps': 0,
  };

  Future<McpAnswer> call(String tool, FeatureJson args) async {
    log.add((tool: tool, args: args));
    return replace?.call(tool, args) ??
        switch (tool) {
          'get_app_summary' => _summary(build: build),
          'list_connected_devices' => McpAnswer(
            false,
            'Active app writer lease: writer.',
            [],
            {'instance': 'x', 'device': 'default', 'writer': 'writer'},
          ),
          'hot_reload' => McpAnswer(false, '✓ Reloaded.', []),
          'assert_widget' => _ok({
            'passed': true,
            'check': 'key',
            'expected': args['key'],
            'found': 1,
          }),
          'inspect_widget' => _reference(args['key']),
          'execute_action_chain' => _ok(
            {
              'passed': true,
              'completedSteps': args['steps'].length,
              'totalSteps': args['steps'].length,
              if (args['review'] == true)
                'review': {'incomplete': false, 'findings': counts},
            },
            images: args['review'] == true
                ? [
                    [1, 2, 3],
                  ]
                : [],
          ),
          'profile_frame_budget' =>
            args['reset'] == true
                ? _frames({
                    'status': 'no_frames_recorded',
                    'sampleCount': 0,
                    'jankPercentage': 0.0,
                    'frameBudgetMs': 8.33,
                  })
                : _frames(_sample),
          'get_errors' => _errors([]),
          'audit_screen_health' => _ok({
            'status': 'ok',
            'requested': 0,
            'visited': 0,
            'audited': 1,
            'failed': 0,
            'skipped': 0,
            'restored': true,
            'incomplete': false,
            'loading': false,
            'findings': {
              'overflows': counts['overflows'],
              'tapTargets': 0,
              'unlabeled': 0,
              'lowContrast': 0,
              'readingOrderJumps': 0,
              'designMismatches': 0,
            },
          }),
          'set_app_settings' => McpAnswer(false, '✓ Applied', []),
          'simulate_network' => McpAnswer(
            false,
            jsonEncode({
              'status': 'success',
              'condition': args['condition'] ?? 'normal',
              if (args['restore'] == true) 'restored': true,
            }),
            [],
          ),
          _ => throw StateError('Unexpected tool $tool'),
        };
  }

  Future<FeatureJson> run({
    FeatureJson plan = const {},
    bool prepare = false,
    bool inspectScreen = false,
    bool inspectOpening = false,
    bool learn = false,
    bool reload = false,
    FeatureReopen? reopen,
    String? expectedInstance,
    String? expectedDevice,
  }) => probeFeature(
    _plan(plan),
    call: call,
    tools: () async => tools,
    prepare: prepare,
    inspectScreen: inspectScreen,
    inspectOpening: inspectOpening,
    learn: learn,
    reload: reload,
    reopen: reopen,
    expectedInstance: expectedInstance,
    expectedDevice: expectedDevice,
    project: (answer) => {
      'ok': !answer.isError,
      'text': answer.text,
      'result': answer.structured,
      if (answer.images.isNotEmpty)
        'artifacts': [
          for (final bytes in answer.images)
            {'id': 'fixture.png', 'bytes': bytes.length},
        ],
    },
  );
}

void _incomplete(FeatureJson answer) {
  expect(answer['passed'], isFalse, reason: '$answer');
  expect(answer['incomplete'], isTrue);
  expect(answer['reason'], isNotEmpty);
}

void main() {
  group('opening text scale', () {
    const modal = {
      'visual': {
        'preview': true,
        'checkpoints': {
          'decimal': {
            'anchor': 'result',
            'states': ['largeText'],
          },
        },
      },
    };

    _Probe screen({bool restored = true, bool drift = false}) {
      final p = _Probe();
      p.replace = (tool, args) {
        if (tool != 'audit_screen_health') return null;
        final scaled = args['condition'] == 'largeText';
        return _ok(
          {
            'status': 'ok',
            'audited': 1,
            'failed': 0,
            'skipped': 0,
            'loading': false,
            'restored': !scaled || restored,
            'incomplete': false,
            'conditions': [
              {
                'name': args['condition'],
                'viewport': scaled && drift ? '480x800' : '411x923',
                'scale': scaled ? 2 : 1,
                'inset': 0,
                'deviceInset': 0,
              },
            ],
            if (args['conventions'] == true)
              'conventions': [
                {'role': 'field'},
              ],
            'findings': {
              ...p.counts,
              'designMismatches': 0,
              'tapTargets': 2,
              if (scaled) ...{'overflows': 1, 'narrowText': 2, 'textHeight': 1},
            },
            if (scaled)
              'layoutHints': [
                {
                  'viewport': '411x923',
                  'kind': 'narrowText',
                  'source': 'lib/editor.dart:33:4',
                  'details': '4 lines in 110dp at 48dp type. PRIVATE CONTENT',
                },
                {
                  'viewport': '411x923',
                  'kind': 'textHeight',
                  'source': 'lib/sidebar.dart:13:7',
                  'details':
                      'text needs 41.91dp in 28dp height at 28dp wide. PRIVATE CONTENT',
                },
              ],
          },
          text: scaled
              ? 'Layout overflows (1):\n- Column at lib/editor.dart:24:9: overflowed by 11.0px on the bottom'
              : '',
        );
      };
      return p;
    }

    test(
      'measures the original screen before a modal with no anchor, preview or action',
      () async {
        final p = screen();
        final result = await p.run(
          prepare: true,
          inspectOpening: true,
          inspectScreen: true,
          learn: true,
          plan: modal,
        );
        expect(result['ready'], true, reason: result.toString());
        final audits = p.log.where((e) => e.tool == 'audit_screen_health');
        expect(audits.map((e) => e.args), [
          {
            'condition': 'current',
            'designQuality': true,
            'conventions': true,
            'preview': false,
          },
          {'condition': 'largeText', 'designQuality': true, 'preview': false},
        ]);
        expect(result['samples'], [
          {'role': 'field'},
        ]);
        expect(p.names, isNot(contains('execute_action_chain')));
        final review = result['screenReview'];
        expect(review['existingIssues'], [
          {'kind': 'tapTargets', 'count': 2},
        ]);
        expect(
          review['largeTextChanges'],
          unorderedEquals([
            {
              'kind': 'overflows',
              'location': 'lib/editor.dart:24:9',
              'overflowPx': 11,
              'count': 1,
            },
            {
              'kind': 'narrowText',
              'location': 'lib/editor.dart:33:4',
              'count': 2,
              'lines': 4,
              'widthDp': 110,
              'typeDp': 48,
              'advisory': true,
            },
            {
              'kind': 'textHeight',
              'location': 'lib/sidebar.dart:13:7',
              'count': 1,
              'neededDp': 41.91,
              'heightDp': 28,
              'widthDp': 28,
              'advisory': true,
            },
          ]),
        );
        expect(review['guidance'], contains('stack panes'));
        expect(jsonEncode(result), isNot(contains('PRIVATE CONTENT')));
      },
    );

    test(
      'unconfirmed restoration or changed viewport stops before implementation',
      () async {
        for (final p in [screen(restored: false), screen(drift: true)]) {
          final result = await p.run(
            prepare: true,
            inspectOpening: true,
            inspectScreen: true,
            plan: modal,
          );
          _incomplete(result);
          expect(result['reason'], contains('Opening text-scale'));
          expect(result, isNot(contains('screenReview')));
          expect(p.names, isNot(contains('execute_action_chain')));
        }
      },
    );

    test(
      'without a requested scale the original measurement is reused',
      () async {
        final p = _Probe();
        final result = await p.run(
          prepare: true,
          inspectOpening: true,
          inspectScreen: true,
        );
        expect(result['screenReview'], {'complete': true, 'audited': 1});
        expect(p.names.where((n) => n == 'audit_screen_health'), hasLength(1));
      },
    );
  });

  test(
    'review measures before edits without sending cases, copy or previews',
    () async {
      final p = _Probe();
      p.replace = (tool, args) => tool != 'audit_screen_health'
          ? null
          : _ok(
              {
                'status': 'ok',
                'audited': 1,
                'restored': true,
                'failed': 0,
                'skipped': 0,
                'incomplete': false,
                'loading': false,
                'findings': {
                  ...p.counts,
                  'designMismatches': 0,
                  'tapTargets': 4,
                  'lowContrast': 1,
                  'textHeight': 2,
                  'offGridSpacing': 5,
                },
              },
              text: '''
Small tap targets (4):
- private-word lib/page.dart:45:12: Tap target 40x40 is smaller than 48x48.
Low contrast text (1):
- confidential contrast 2.68:1 (#aaaaaa on #ffffff), needs 3:1 for an icon. Code: Icon lib/page.dart:13:7.
''',
            );
      final result = await p.run(
        prepare: true,
        inspectScreen: true,
        plan: {
          'visual': {
            'learn': 'off',
            'preview': true,
            'viewports': ['tablet'],
            'states': ['largeText'],
            'failOn': ['textHeight'],
          },
        },
      );
      expect(result['ready'], isTrue);
      final review = result['screenReview'];
      expect(review['complete'], isTrue);
      expect(review['existingIssues'], [
        {
          'kind': 'tapTargets',
          'count': 4,
          'actual': '40x40',
          'minimum': '48x48',
          'location': 'lib/page.dart:45:12',
        },
        {
          'kind': 'lowContrast',
          'count': 1,
          'actual': '2.68:1',
          'minimum': '3:1',
          'location': 'lib/page.dart:13:7',
        },
        {'kind': 'textHeight', 'count': 2},
      ]);
      expect(jsonEncode(result), isNot(contains('private-word')));
      expect(jsonEncode(result), isNot(contains('confidential')));
      expect(p.names, isNot(contains('execute_action_chain')));
      expect(
        p.log.where((row) => row.tool == 'audit_screen_health').single.args,
        {'designQuality': true},
      );
      final verified = await p.run();
      expect(verified['passed'], isFalse);
      expect(verified['incomplete'], isFalse);
    },
  );

  test(
    'reuse style audit and distinguish missing coverage from zero issues',
    () async {
      final p = _Probe();
      final measured = await p.run(
        prepare: true,
        inspectScreen: true,
        learn: true,
      );
      expect(measured['screenReview'], {'complete': true, 'audited': 1});
      expect(p.names.where((n) => n == 'audit_screen_health'), hasLength(1));
      expect(p.log.last.args['conventions'], isTrue);
      p.replace = (tool, args) => tool == 'audit_screen_health'
          ? _ok({'status': 'busy', 'reason': 'hidden text'})
          : null;
      final missing = await p.run(prepare: true, inspectScreen: true);
      expect(missing['ready'], isTrue);
      expect(missing['screenReview'], {'complete': false});
      expect(jsonEncode(missing), isNot(contains('hidden text')));
      _incomplete(await p.run(prepare: true, inspectScreen: true, learn: true));
    },
  );

  test('plain readiness does not take an extra audit', () async {
    final p = _Probe();
    final result = await p.run(prepare: true);
    expect(result.containsKey('screenReview'), isFalse);
    expect(p.names, isNot(contains('audit_screen_health')));
  });

  test('form guidance distinguishes text entry from toggle-only batches', () {
    FeaturePlan batch(Map<String, Object> fields) => _plan({
      'cases': [
        {
          'name': 'editor',
          'steps': [_tap, _check],
          'retry': {
            'steps': [
              {
                'tool': 'fill_form',
                'arguments': {'fields': fields},
              },
              _check,
            ],
          },
        },
      ],
    });
    expect(_plan().exercisesTextFields, isFalse);
    expect(batch({'subscribe': true}).exercisesTextFields, isFalse);
    expect(
      batch({'subscribe': false, 'title': ''}).exercisesTextFields,
      isTrue,
    );
  });

  group('guarded reopen after reload', () {
    const config = {
      'type': 'FolderDialog',
      'close': 'Cancel',
      'open': 'New Folder',
    };
    final recipe = FeatureReopen(config);
    const edit = {
      'tool': 'enter_text',
      'arguments': {'key': 'name', 'text': 'Weekend'},
    };
    const enabled = {
      'tool': 'assert_widget',
      'arguments': {'key': 'commit', 'enabled': true},
    };
    FeatureJson spec([List prefix = const [edit]]) => {
      'cases': [
        {
          'name': 'Enable',
          'steps': [...prefix, enabled],
        },
      ],
    };
    late _Probe app;
    late int cases, transitions;
    late bool persist;
    late McpAnswer? Function()? onReopen;
    late McpAnswer? Function(String, FeatureJson)? intercept;
    Future<FeatureJson> run({FeatureJson? plan, bool prepare = false}) =>
        app.run(
          plan: plan ?? spec(),
          prepare: prepare,
          reload: !prepare,
          reopen: recipe,
          expectedInstance: 'x',
          expectedDevice: 'default',
        );
    setUp(() {
      app = _Probe();
      app.tools.addAll(['wait_for', 'enter_text']);
      cases = 0;
      transitions = 0;
      persist = false;
      onReopen = null;
      intercept = null;
      app.replace = (tool, args) {
        final override = intercept?.call(tool, args);
        if (override != null) return override;
        if (tool != 'execute_action_chain') return null;
        final steps = args['steps'] as List;
        if (steps.length == recipe.steps.length) {
          transitions++;
          expect(steps, recipe.steps);
          return onReopen?.call();
        }
        cases++;
        if (cases == 1 || persist) {
          return McpAnswer(true, 'disabled', [], {
            'passed': false,
            'completedSteps': steps.length - 1,
            'totalSteps': steps.length,
            'failedStep': steps.length,
          });
        }
        return null;
      };
    });

    test(
      'negotiates availability before editing and never taps in prepare',
      () async {
        final result = await run(prepare: true);
        expect(result['ready'], true);
        expect(result['reopenSupported'], true);
        expect(app.names, isNot(contains('execute_action_chain')));
        app.tools.remove('wait_for');
        _incomplete(await run(prepare: true));
      },
    );

    test(
      'one guarded transition rechecks the original cases without another reload',
      () async {
        final result = await run();
        expect(result['passed'], true, reason: jsonEncode(result));
        expect(
          result['beforeReopen']['cases']['phases'].single['failedStep'],
          2,
        );
        expect(result['beforeReopen']['passed'], false);
        expect(result['recheck']['case'], 'Enable');
        expect(result['recheck']['status'], 'passed');
        expect(result['recheck']['reopened'], true);
        expect(result['cases']['completed'], 1);
        expect(app.names.where((name) => name == 'hot_reload'), hasLength(1));
        final chains = app.log
            .where((c) => c.tool == 'execute_action_chain')
            .map((c) => c.args['steps'])
            .toList();
        expect(chains.first, chains.last);
        final guard = chains[1] as List;
        expect(guard.map((s) => s['tool']), [
          'assert_widget',
          'wait_for',
          'tap_widget',
          'wait_for',
          'assert_widget',
          'tap_widget',
          'wait_for',
          'assert_widget',
        ]);
        expect(
          [
            for (final i in [0, 4, 7]) guard[i]['arguments']['count'],
          ],
          [1, 0, 1],
        );
        expect(
          [
            for (final i in [2, 5]) guard[i]['arguments']['key'],
          ],
          ['Cancel', 'New Folder'],
        );
        expect(app.names.where((name) => name == 'get_errors'), hasLength(2));
      },
    );

    test('a genuine failure never recurses or becomes a pass', () async {
      persist = true;
      final result = await run();
      expect(result['passed'], false);
      expect(result['incomplete'], false);
      expect(result['recheck']['status'], 'failed');
      expect(cases, 2);
      expect(transitions, 1);
    });

    test('a passing first observation never reopens', () async {
      intercept = (name, args) => name == 'execute_action_chain'
          ? _ok({'passed': true, 'completedSteps': 2, 'totalSteps': 2})
          : null;
      final result = await run();
      expect(result['passed'], true);
      expect(result.containsKey('recheck'), false);
      expect(
        app.names.where((name) => name == 'execute_action_chain'),
        hasLength(1),
      );
    });

    for (final kind in [
      'keyboardCovered',
      'notVisible',
      'notActionable',
      'ambiguous',
      'loading',
    ]) {
      test('preserves $kind and skips the transition', () async {
        intercept = (name, args) => name == 'execute_action_chain'
            ? McpAnswer(true, 'loading message from app', [], {
                'passed': false,
                'completedSteps': 1,
                'totalSteps': 2,
                'failedStep': 2,
                'failureKind': kind,
              })
            : null;
        final result = await run();
        expect(result['passed'], false);
        expect(result['incomplete'], kind == 'loading');
        expect(result['diagnosis']['kind'], kind);
        expect(result['diagnosis']['case'], 'Enable');
        expect(result['diagnosis']['failedStep'], 2);
        expect(
          jsonEncode(result['diagnosis']),
          isNot(contains('message from app')),
        );
        expect(
          app.names.where((n) => n == 'execute_action_chain'),
          hasLength(1),
        );
        expect(app.names.contains('audit_screen_health'), kind != 'loading');
        expect(result.containsKey('recheck'), false);
      });
    }

    test(
      'a mismatch can be rechecked without losing the initial diagnosis',
      () async {
        var initial = true;
        intercept = (name, args) {
          if (name != 'execute_action_chain' || !initial) return null;
          initial = false;
          cases++;
          return McpAnswer(true, 'error', [], {
            'passed': false,
            'completedSteps': 1,
            'totalSteps': 2,
            'failedStep': 2,
            'failureKind': 'enabledMismatch',
          });
        };
        final r = await run();
        expect(r['passed'], true);
        expect(r['diagnosis']['kind'], 'passedAfterReopen');
        expect(r['beforeReopen']['diagnosis']['kind'], 'enabledMismatch');
        expect(transitions, 1);
      },
    );

    test(
      'never infers a diagnosis from prose, an untrusted code, or impossible counts',
      () async {
        for (final kind in [null, 'not-enumerated', 'loading']) {
          intercept = (name, args) => name == 'execute_action_chain'
              ? McpAnswer(true, 'keyboardCovered loading', [], {
                  'passed': false,
                  'completedSteps': kind == 'loading' ? 0 : 1,
                  'totalSteps': 2,
                  'failedStep': 2,
                  'failureKind': ?kind,
                })
              : null;
          final r = await app.run(plan: spec());
          expect(r.containsKey('diagnosis'), false);
        }
      },
    );

    test('no recheck after a tap or non-assertion failure', () async {
      final result = await run(plan: spec([_tap, edit]));
      expect(result.containsKey('recheck'), false);
      intercept = (name, args) => name == 'execute_action_chain'
          ? McpAnswer(true, 'edit failed', [], {
              'passed': false,
              'failedStep': 1,
            })
          : null;
      expect((await run()).containsKey('recheck'), false);
      expect(transitions, 0);
    });

    for (final cause in [
      'error',
      'visual',
      'unavailable',
      'missing',
      'truncated',
      'contradictory',
      'cleanup',
    ]) {
      test('stops on $cause before attempting a transition', () async {
        if (cause == 'error')
          intercept = (name, args) => name == 'get_errors'
              ? _errors([
                  {
                    'beforeReload': false,
                    'message': 'oops',
                    'kind': 'exception',
                  },
                ])
              : null;
        if (cause == 'visual') app.counts['overflows'] = 1;
        if (cause == 'unavailable' || cause == 'missing')
          intercept = (name, args) => name == 'execute_action_chain'
              ? McpAnswer(true, 'unknown', [], {
                  'passed': false,
                  if (cause != 'missing') 'failedStep': 2,
                  'status': 'unavailable',
                })
              : null;
        if (cause == 'truncated' || cause == 'contradictory') {
          intercept = (name, args) => name == 'execute_action_chain'
              ? McpAnswer(true, 'unknown', [], {
                  'passed': false,
                  'failedStep': 2,
                  'totalSteps': 2,
                  if (cause == 'contradictory') 'completedSteps': 2,
                })
              : null;
        }
        if (cause == 'cleanup') {
          final unsafe = spec();
          unsafe['cases'].first['network'] = 'offline';
          await expectLater(run(plan: unsafe), throwsFormatException);
          expect(app.log, isEmpty);
        } else {
          final result = await run();
          expect(
            result.containsKey('recheck'),
            false,
            reason: jsonEncode(result),
          );
        }
        expect(transitions, 0);
      });
    }

    for (final cause in [
      'interrupted',
      'short',
      'failed',
      'new errors',
      'target',
    ]) {
      test('unconfirmed reopen ($cause) prevents another action', () async {
        if (cause == 'new errors') {
          intercept = (name, args) =>
              name == 'get_app_summary' && transitions == 1
              ? _summary(errorCount: 1)
              : null;
        } else if (cause == 'target') {
          var leases = 0;
          intercept = (name, args) =>
              name == 'list_connected_devices' &&
                  args['writer'] == 'acquire' &&
                  ++leases == 2
              ? _ok({
                  'writer': 'writer',
                  'instance': 'different',
                  'device': 'default',
                })
              : null;
        } else {
          onReopen = () => switch (cause) {
            'interrupted' => throw StateError('connection lost'),
            'short' => _ok({
              'passed': true,
              'totalSteps': 8,
              'completedSteps': 7,
            }),
            _ => McpAnswer(true, 'No match', [], {
              'passed': false,
              'failedStep': 4,
            }),
          };
        }
        final result = await run();
        _incomplete(result);
        expect(result['recheck']['status'], 'incomplete');
        if (cause == 'failed') {
          expect(result['recheck']['transitionFailedStep'], 4);
          expect(result['reason'], contains('step 4 (wait_for)'));
        }
        expect(result['beforeReopen']['cases']['completed'], 0);
        expect(cases, 1);
        expect(transitions, cause == 'target' ? 0 : 1);
      });
    }

    test('operator keys are explicit and cannot be supplied by the plan', () {
      for (final invalid in <FeatureJson>[
        {...config, 'open': 'Cancel'},
        {...config, 'close': ' '},
        {...config, 'type': 'Foo()'},
        {...config, 'type': null},
        {...config, 'extra': 'tap'},
      ]) {
        expect(() => FeatureReopen(invalid), throwsFormatException);
      }
      expect(() => _plan({'reopen': config}), throwsFormatException);
    });
  });

  group('case checkpoints', () {
    const cases = [
      {
        'name': 'Edit',
        'settings': {'theme': 'dark'},
        'steps': [_tap, _check],
      },
      {
        'name': 'List',
        'steps': [
          {
            'tool': 'assert_widget',
            'arguments': {'key': 'home'},
          },
        ],
      },
    ];
    FeatureJson plan(Object? checkpoints, {bool preview = false}) => {
      'cases': cases,
      'visual': {
        'checkpoints': checkpoints,
        'preview': preview,
        'states': ['largeText'],
        'designSpec': {
          'spacing': [8, 12],
        },
      },
    };
    McpAnswer audit(
      Map args, {
      bool? anchor = true,
      int overflows = 0,
      int cropped = 0,
      int inset = 0,
      bool partial = false,
    }) => _ok(
      {
        'status': partial ? 'partial' : 'ok',
        'restored': true,
        'incomplete': partial,
        'loading': false,
        'failed': 0,
        'skipped': 0,
        'audited': 1,
        'conditions': [
          {
            'name': args['condition'],
            'viewport': '390x810',
            'scale': args['condition'] == 'largeText' ? 2 : 1,
            'inset': inset,
            'deviceInset': inset,
            'anchorVisible': ?anchor,
          },
        ],
        'findings': {
          'overflows': overflows,
          if (cropped > 0) 'textHeight': cropped,
          'tapTargets': 0,
          'unlabeled': 0,
          'lowContrast': 0,
          'readingOrderJumps': 0,
          'designMismatches': 0,
        },
      },
      images: args['preview'] == true
          ? [
              [1, 2],
            ]
          : [],
    );

    test('only selected advisory categories block a checkpoint', () async {
      final app = _Probe()
        ..replace = (tool, args) => tool == 'audit_screen_health'
            ? audit(
                args,
                cropped:
                    args['anchor'] == 'result' &&
                        args['condition'] == 'largeText'
                    ? 2
                    : 0,
              )
            : null;
      final spec = plan(true);
      expect((await app.run(plan: spec))['passed'], isTrue);
      spec['visual']['failOn'] = ['smallNavigation'];
      expect((await app.run(plan: spec))['passed'], isTrue);
      spec['visual']['failOn'] = ['textHeight'];
      final result = await app.run(plan: spec);
      expect(result['passed'], isFalse);
      expect(result['incomplete'], isFalse);
      final issue = result['visual']['findings'].single;
      expect(issue['severity'], 'error');
      expect(issue['count'], 2);
      expect(issue['phase'], 'Edit');
      expect(
        result['visual']['checkpoints'].first['states'].last['passed'],
        isFalse,
      );
      expect(result['visual']['checkpoints'].last['passed'], isTrue);
      for (final invalid in [
        'textHeight',
        [],
        ['overflows'],
        ['typo'],
        ['narrowText', 'narrowText'],
      ]) {
        spec['visual']['failOn'] = invalid;
        expect(() => _plan(spec), throwsFormatException);
      }
    });

    test(
      'measures each screen before cleanup, retains earlier defects and never replays actions',
      () async {
        final app = _Probe()
          ..replace = (tool, args) => tool != 'audit_screen_health'
              ? null
              : audit(
                  args,
                  overflows:
                      args['anchor'] == 'result' &&
                          args['condition'] == 'largeText'
                      ? 1
                      : 0,
                );
        final answer = await app.run(plan: plan(true));
        expect(answer['passed'], false);
        expect(answer['incomplete'], false);
        expect(answer['cases']['completed'], 2);
        final visual = answer['visual'];
        expect(visual['checkpoints'].map((c) => c['passed']), [false, true]);
        expect(visual['findings'].single['phase'], 'Edit');
        expect(visual['findings'].single['state'], 'largeText');
        expect(
          app.names.where(
            {
              'set_app_settings',
              'execute_action_chain',
              'audit_screen_health',
            }.contains,
          ),
          [
            'set_app_settings',
            'execute_action_chain',
            'audit_screen_health',
            'audit_screen_health',
            'set_app_settings',
            'execute_action_chain',
            'audit_screen_health',
            'audit_screen_health',
          ],
        );
        final samples = app.log
            .where((e) => e.tool == 'audit_screen_health')
            .map((e) => e.args)
            .toList();
        expect(samples.map((s) => s['anchor']), [
          'result',
          'result',
          'home',
          'home',
        ]);
        expect(samples.map((s) => s.containsKey('designSpec')), [
          false,
          false,
          true,
          true,
        ]);
        expect(jsonEncode(samples), isNot(contains('9.81')));
      },
    );
    test(
      'a map selects a distinct screen marker and leaves final review intact',
      () async {
        final app = _Probe()
          ..replace = (tool, args) =>
              tool == 'audit_screen_health' ? audit(args) : null;
        final answer = await app.run(plan: plan({'Edit': 'panel'}));
        expect(answer['passed'], isTrue);
        expect(answer['visual']['checkpoints'].single['phase'], 'Edit');
        expect(
          app.log
              .where((e) => e.tool == 'audit_screen_health')
              .map((e) => e.args['anchor']),
          ['panel', 'panel', null, null],
        );
      },
    );
    for (final value in [null, false]) {
      test(
        'missing or hidden anchor $value stops actions and restores settings',
        () async {
          final app = _Probe()
            ..replace = (tool, args) => tool == 'audit_screen_health'
                ? audit(args, anchor: value)
                : null;
          final answer = await app.run(plan: plan(true, preview: true));
          _incomplete(answer);
          final visual = answer['visual'];
          expect(visual['findings'].first['kind'], 'anchor');
          expect(visual['findings'].first['phase'], 'Edit');
          expect(visual['artifacts'].single['phase'], 'Edit');
          expect(
            app.names.where((s) => s == 'execute_action_chain'),
            hasLength(1),
          );
          expect(
            app.names.where((s) => s == 'audit_screen_health'),
            hasLength(1),
          );
          expect(app.log.last.args, {'theme': 'light'});
        },
      );
    }
    test(
      'retain the failed viewport preview when later sizes were skipped',
      () async {
        final app = _Probe()
          ..replace = (tool, args) => tool == 'audit_screen_health'
              ? audit(args, anchor: false, partial: true)
              : null;
        final spec = plan(true, preview: true);
        spec['visual']['viewports'] = ['390x810', '1180x800'];
        final answer = await app.run(plan: spec);
        _incomplete(answer);
        final visual = answer['visual'];
        expect(visual['findings'].first['viewport'], '390x810');
        expect(visual['artifacts'].single, containsPair('state', 'current'));
        expect(visual['artifacts'].single, containsPair('viewport', '390x810'));
      },
    );
    for (final selected in [
      true,
      {'Edit': 'panel'},
    ]) {
      test(
        'a duplicated preview across phases cannot certify a second screen ($selected)',
        () async {
          final app = _Probe()
            ..replace = (tool, args) =>
                tool == 'audit_screen_health' ? audit(args) : null;
          final spec = plan(selected, preview: true);
          spec['visual'].remove('states');
          final answer = await app.run(plan: spec);
          _incomplete(answer);
          expect(answer['visual']['findings'].single['kind'], 'preview');
          expect(answer['visual']['artifacts'], hasLength(1));
        },
      );
    }
    test('require a real keyboard only on the typing checkpoint', () async {
      final spec = plan({
        'Edit': {
          'anchor': 'amount',
          'states': ['keyboardOpen', 'largeText'],
        },
        'List': 'home',
      });
      final app = _Probe()
        ..replace = (tool, args) => tool == 'audit_screen_health'
            ? audit(args, inset: args['anchor'] == 'amount' ? 249 : 0)
            : null;
      final answer = await app.run(plan: spec);
      expect(answer['passed'], isTrue);
      expect(
        app.log
            .where((e) => e.tool == 'audit_screen_health')
            .map((e) => e.args['condition']),
        ['keyboardOpen', 'largeText', 'current', 'largeText'],
      );
      app.replace = (tool, args) =>
          tool == 'audit_screen_health' ? audit(args) : null;
      _incomplete(await app.run(plan: spec));
      expect(app.log.last.args, {'theme': 'light'});
      spec['visual']['viewports'] = ['phone'];
      expect(() => _plan(spec), throwsFormatException);
    });
    test('local state lists count toward the total sample budget', () {
      final spec = plan(<String, dynamic>{
        for (var i = 0; i < 5; i++)
          'step $i': {
            'anchor': 'result',
            'states': ['largeText', 'simulatedKeyboard'],
          },
      });
      spec['visual'].remove('states');
      spec['cases'] = [
        for (var i = 0; i < 5; i++)
          {
            'name': 'step $i',
            'steps': [_check],
          },
      ];
      expect(() => _plan(spec), throwsFormatException);
      spec['visual']['checkpoints']['step 0'] = 'result';
      spec['visual']['checkpoints']['step 1'] = 'result';
      expect(_plan(spec).checkpoints, hasLength(5));
    });
    test('reject invalid checkpoint coverage before any app calls', () async {
      final app = _Probe();
      for (final value in [
        null,
        [],
        {},
        'all',
        {'Missing': 'title'},
        {'List': ' '},
        {'List': 3},
        {
          'List': {'anchor': 'a'},
        },
        {
          'List': {'anchor': 'a', 'states': null},
        },
        {
          'List': {
            'anchor': 'a',
            'states': ['current'],
          },
        },
        {
          'List': {
            'anchor': 'a',
            'states': ['keyboardOpen'],
            'other': 1,
          },
        },
      ]) {
        await expectLater(
          Future.sync(() => app.run(plan: plan(value))),
          throwsFormatException,
        );
      }
      expect(() => _plan({...plan(true), ..._profile}), throwsFormatException);
      expect(
        () => _plan({
          ...plan(true),
          'cases': [
            for (var i = 0; i < 7; i++)
              {
                'name': 'case $i',
                'steps': [_check],
              },
          ],
        }),
        throwsFormatException,
      );
      expect(app.names, isEmpty);
    });
    test(
      'retry labels and restart readback keep the correct case identities',
      () {
        final planned = _plan({
          ...plan(true),
          'cases': [
            {
              'name': 'Open',
              'steps': [_check],
              'retry': {
                'steps': [_check],
              },
            },
            {
              'name': 'Save',
              'steps': [_check],
            },
          ],
          'afterRestart': [
            {
              'name': 'Save',
              'steps': [_check],
            },
          ],
        });
        expect(planned.checkpoints.keys, ['Open', 'Open (retry)', 'Save']);
        expect(planned.readback.checkpoints, {'Save': 'result'});
      },
    );
  });

  test(
    'only a learning run captures the reference and it skips previews and actions',
    () async {
      final plan = {
        'visual': {
          'learn': 'enforce',
          'viewports': ['phone'],
          'preview': true,
        },
      };
      final preflight = _Probe();
      expect((await preflight.run(plan: plan, prepare: true))['ready'], isTrue);
      expect(preflight.names, isNot(contains('audit_screen_health')));
      final app = _Probe();
      expect(
        (await app.run(plan: plan, prepare: true, learn: true))['ready'],
        isTrue,
      );
      expect(
        app.log.where((e) => e.tool == 'audit_screen_health').single.args,
        {
          'viewports': ['phone'],
          'conventions': true,
          'designQuality': true,
        },
      );
      expect(app.names, isNot(contains('execute_action_chain')));
    },
  );

  test(
    'transient findings survive cleanup even when the final audit is clean',
    () async {
      final app = _Probe();
      final plan = {
        'cases': [
          {
            'name': 'dialog',
            'steps': [_check],
            'review': true,
          },
        ],
      };
      app.counts['lowContrast'] = 1;
      final answer = await app.run(plan: plan);
      expect(answer['passed'], false);
      expect(answer['incomplete'], false);
      expect(answer['visual']['findings'].single['phase'], 'dialog');
      app.counts['lowContrast'] = 0;
      app.counts['readingOrderJumps'] = 1;
      expect((await app.run(plan: plan))['passed'], true);
      app.counts.remove('overflows');
      expect((await app.run(plan: plan))['incomplete'], true);
    },
  );

  test('the writer instance is pinned and checked before dispatch', () async {
    final app = _Probe();
    final ready = await app.run(prepare: true);
    expect(ready['instance'], 'x');
    expect(ready['device'], 'default');
    _incomplete(
      await app.run(expectedInstance: 'other', expectedDevice: 'default'),
    );
    _incomplete(await app.run(expectedInstance: 'x', expectedDevice: 'other'));
    expect(app.names, isNot(contains('execute_action_chain')));
    final answer = await app.run(
      expectedInstance: 'x',
      expectedDevice: 'default',
    );
    expect(answer['passed'], isTrue);
    expect(answer['instance'], 'x');
    expect(answer['device'], 'default');
    expect(app.log[app.names.indexOf('execute_action_chain') - 1].args, {
      'writer': 'status',
    });

    app.log.clear();
    app.replace = (t, a) =>
        t == 'list_connected_devices' && a['writer'] == 'status'
        ? _ok({
            'instance': 'replacement',
            'device': 'default',
            'writer': 'writer',
          })
        : null;
    await expectLater(app.run(reload: true), throwsStateError);
    expect(app.names, isNot(contains('hot_reload')));
    expect(app.names, isNot(contains('execute_action_chain')));
  });

  test(
    'a stale warning is permitted only before an intentional hot reload',
    () async {
      const stale =
          '• Route: /\n• Code: lib/page.dart changed. Call hot_reload.';
      final app = _Probe()
        ..replace = (t, _) =>
            t == 'get_app_summary' ? _summary(text: stale) : null;
      _incomplete(await app.run());
      _incomplete(await app.run(prepare: true));
      expect(app.names, isNot(contains('list_connected_devices')));
      _incomplete(await app.run(reload: true));
      expect(app.names, contains('hot_reload'));
      expect(app.names, isNot(contains('execute_action_chain')));

      app.log.clear();
      app.replace = (t, a) => t == 'get_app_summary' && a['setup'] == true
          ? _summary(text: stale)
          : null;
      final current = await app.run(reload: true);
      expect(current['passed'], isTrue, reason: '$current');
      expect(
        app.names,
        containsAllInOrder([
          'hot_reload',
          'get_app_summary',
          'execute_action_chain',
        ]),
      );
      app.log.clear();
      app.replace = (t, a) =>
          t == 'get_app_summary' && app.names.contains('execute_action_chain')
          ? _summary(text: stale)
          : null;
      _incomplete(await app.run());
      expect(app.names, contains('execute_action_chain'));
    },
  );

  test(
    'inactive, paused, starting and disconnected devices stop before actions',
    () async {
      for (final warning in [
        '• App inactive: a system dialog is covering the app.',
        '• App window: paused (not visible).',
        '• Starting: main() has not called runApp yet.',
        '• Device: Android phone is locked.',
      ]) {
        final app = _Probe()
          ..replace = (t, _) =>
              t == 'get_app_summary' ? _summary(text: warning) : null;
        _incomplete(await app.run(reload: true));
        expect(app.names, ['get_app_summary']);
      }
    },
  );

  test(
    'missing source evidence is incomplete and reference text is omitted',
    () async {
      final app = _Probe();
      final plan = {
        'references': ['original'],
      };
      final ready = await app.run(plan: plan, prepare: true);
      expect(jsonEncode(ready), isNot(contains('Current draft')));
      expect(ready['references'].single['style']['text'].single['weight'], 600);
      final data = jsonDecode(_reference('original').text) as Map;
      for (final body in [
        '{...',
        jsonEncode({...data, 'source': null}),
        jsonEncode({
          ...data,
          'reference': {'calls': []},
        }),
        jsonEncode({
          ...data,
          'reference': {'note': 'App sources unavailable.'},
        }),
      ]) {
        app.replace = (t, _) =>
            t == 'inspect_widget' ? McpAnswer(false, body, []) : null;
        _incomplete(await app.run(plan: plan, prepare: true));
      }
    },
  );

  test(
    'malformed or late error evidence cannot produce a clean result',
    () async {
      final app = _Probe();
      for (final errors in [
        {'hasErrors': false, 'count': 1, 'errors': []},
        {'hasErrors': true, 'count': 0, 'errors': []},
        {
          'hasErrors': true,
          'count': 1,
          'errors': ['unstructured'],
        },
        {
          'hasErrors': true,
          'count': 1,
          'errors': [
            {'beforeReload': true},
          ],
        },
        {'hasErrors': false, 'count': 0, 'errors': [], 'status': 'partial'},
      ]) {
        app.replace = (t, _) => t == 'get_errors' ? _ok(errors) : null;
        _incomplete(await app.run());
      }
      app.replace = (t, _) =>
          t == 'get_app_summary' && app.names.contains('get_errors')
          ? _summary(errorCount: 1)
          : null;
      _incomplete(await app.run());
    },
  );

  test(
    'old profile samples and impossible counters never satisfy a budget',
    () async {
      expect(
        () => _plan({
          'performance': {'minFrames': 121, 'maxJankPercent': 10},
        }),
        throwsFormatException,
      );
      final app = _Probe()..build = 'profile';
      app.replace = (t, a) => t == 'profile_frame_budget' && a['reset'] == true
          ? _frames(_sample)
          : null;
      _incomplete(await app.run(plan: _profile));
      expect(app.names, isNot(contains('execute_action_chain')));
      for (final stats in [
        {..._sample, 'uiOverruns': -1},
        {..._sample, 'rasterOverruns': 3},
        {..._sample, 'jankPercentage': -5},
        {..._sample, 'sampleCount': 121},
        {..._sample, 'jankPercentage': 0},
        {..._sample, 'highLatencyCount': 41},
        {
          ..._sample,
          'note': 'App window is not visible, so new frames are not profiled.',
        },
      ]) {
        app.replace = (t, a) =>
            t == 'profile_frame_budget' && a.isEmpty ? _frames(stats) : null;
        _incomplete(await app.run(plan: _profile));
      }
      expect(
        frameVerdict({
          'maxJankPercent': 5,
        }, 'Frame Budget & Jank Profile:\n{...')['incomplete'],
        isTrue,
      );
    },
  );

  test(
    'plan rejects executable input, unsupported predicates and unchecked retries',
    () {
      for (final extra in <FeatureJson>[
        {'id': '../wrong'},
        {
          'commands': ['touch x'],
        },
        {'team': {}},
        {
          'references': [''],
        },
        {
          'performance': {'maxJankPercent': 101},
        },
        {
          'visual': {
            'pairs': [
              {'reference': 'x', 'target': 'x'},
            ],
          },
        },
        for (final args in [
          {},
          {'count': 1},
          {'text': 'OK', 'enabled': true},
          {'key': 'x', 'target': 'y'},
          {'key': 'x', 'visibility': 'none'},
          {'key': 'x', 'exact': true},
          {'type': 'Text', 'count': -1},
        ])
          {
            'cases': [
              {
                'name': 'empty',
                'steps': [
                  {'tool': 'assert_widget', 'arguments': args},
                ],
              },
            ],
          },
        {
          'cases': [
            {
              'name': 'retry',
              'steps': [_check],
              'retry': {
                'steps': [_tap],
              },
            },
          ],
        },
      ]) {
        expect(() => _plan(extra), throwsFormatException, reason: '$extra');
      }
      expect(_plan().canRepeat, isTrue);
      expect(
        _plan({
          'cases': [
            {
              'name': 'retry',
              'steps': [_check],
              'retry': {
                'steps': [_tap, _check],
              },
            },
          ],
        }).canRepeat,
        isFalse,
      );
      expect(
        _plan({
          'cases': [
            {
              'name': 'scaled',
              'settings': {'textScale': 2},
              'steps': [_check],
            },
          ],
        }).canRepeat,
        isFalse,
      );
    },
  );

  test(
    'prepare requires visible, identity-matched references before any edit',
    () async {
      final app = _Probe();
      final plan = {
        'references': ['original'],
      };
      final ready = await app.run(plan: plan, prepare: true);
      expect(ready['ready'], isTrue);
      expect(
        ready['references'].single['source']['loc'],
        'lib/converter.dart:46:9',
      );
      expect(app.log.first.args, {'setup': true});
      expect(
        app.log.firstWhere((e) => e.tool == 'list_connected_devices').args,
        {'writer': 'acquire'},
      );
      expect(app.log.firstWhere((e) => e.tool == 'assert_widget').args, {
        'key': 'original',
        'visibility': 'visible',
      });
      expect(app.log.last.args, {'key': 'original', 'reference': true});
      expect(app.names, isNot(contains('execute_action_chain')));

      app.replace = (tool, _) =>
          tool == 'inspect_widget' ? _reference('similar') : null;
      _incomplete(await app.run(plan: plan, prepare: true));
      app.log.clear();
      app.replace = (tool, _) =>
          tool == 'assert_widget' ? _ok({'passed': false}) : null;
      final absent = await app.run(
        plan: {
          'references': ['history.save', 'history.open'],
        },
        prepare: true,
      );
      _incomplete(absent);
      expect(absent['missingReferences'], ['history.save', 'history.open']);
      expect(absent['reason'], contains('new controls'));
      expect(app.names, isNot(contains('inspect_widget')));
      expect(app.names, isNot(contains('execute_action_chain')));
    },
  );

  test(
    'disconnect, missing dependencies and conflicts stop before actions',
    () async {
      final app = _Probe();
      app.replace = (t, _) =>
          t == 'get_app_summary' ? _summary(connected: false) : null;
      _incomplete(await app.run());
      expect(app.names, ['get_app_summary']);
      app.replace = null;
      app.tools.remove('audit_screen_health');
      _incomplete(await app.run());
      expect(app.names, isNot(contains('list_connected_devices')));
      app.tools.add('audit_screen_health');
      for (final blocked in ['list_connected_devices', 'hot_reload']) {
        app.replace = (t, _) =>
            t == blocked ? McpAnswer(true, 'refused', []) : null;
        _incomplete(await app.run(reload: true));
        expect(app.names.last, blocked);
      }
      expect(app.names, isNot(contains('execute_action_chain')));
    },
  );

  test(
    'successful reload runs each phase once and exports fixture images',
    () async {
      final app = _Probe();
      final answer = await app.run(
        reload: true,
        plan: {
          'cases': [
            {
              'name': 'convert',
              'steps': [_tap, _check],
              'review': true,
              'retry': {
                'steps': [_check],
              },
            },
          ],
        },
      );
      expect(answer['passed'], isTrue, reason: '$answer');
      expect(answer['incomplete'], isFalse);
      expect(answer['cases']['completed'], 2);
      expect(answer['artifacts'].single, {'id': 'fixture.png', 'bytes': 3});
      expect(answer['app'].containsKey('text'), isFalse);
      expect(
        app.names,
        containsAllInOrder([
          'hot_reload',
          'execute_action_chain',
          'execute_action_chain',
          'audit_screen_health',
          'get_errors',
          'get_app_summary',
        ]),
      );
    },
  );

  test(
    'cleanup runs in reverse on failure, incomplete cleanup stops review',
    () async {
      final app = _Probe();
      final plan = {
        'cases': [
          {
            'name': 'offline',
            'network': 'offline',
            'settings': {'textScale': 2},
            'steps': [_check],
          },
        ],
      };
      app.replace = (t, a) {
        if (t == 'execute_action_chain')
          return McpAnswer(true, 'Value mismatch', [], {
            'passed': false,
            'completedSteps': 0,
            'totalSteps': 1,
            'failedStep': 1,
          });
        if (t == 'simulate_network' && a['restore'] == true)
          return McpAnswer(true, 'No reply', []);
        return null;
      };
      final answer = await app.run(plan: plan);
      _incomplete(answer);
      expect(answer['cases']['cleanupFailures'], isNotEmpty);
      final cleanup = app.log
          .where((e) => e.tool != 'list_connected_devices')
          .toList();
      expect(cleanup[cleanup.length - 2].args, {'restore': true});
      expect(app.log.last.args, {'textScale': 0});
      expect(app.names, isNot(contains('audit_screen_health')));
    },
  );

  test(
    'a confirmed assertion failure is repairable and is never replayed here',
    () async {
      final app = _Probe();
      app.replace = (t, _) => t == 'execute_action_chain'
          ? McpAnswer(true, 'Wrong value', [], {
              'passed': false,
              'completedSteps': 0,
              'totalSteps': 1,
              'failedStep': 1,
              'failureReason': 'Wrong value',
            })
          : null;
      final answer = await app.run();
      expect(answer['passed'], isFalse);
      expect(answer['incomplete'], isFalse);
      expect(answer['failure'], contains('Wrong value'));
      expect(app.names.where((t) => t == 'execute_action_chain'), hasLength(1));
    },
  );

  test(
    'partially executed, refused or unreviewed phases cannot pass',
    () async {
      for (final reply in <FeatureJson>[
        {'passed': true, 'completedSteps': 0, 'totalSteps': 1},
        {
          'passed': true,
          'completedSteps': 1,
          'totalSteps': 1,
          'review': {'incomplete': true},
        },
        for (final status in ['refused', 'unavailable'])
          {
            'passed': false,
            'completedSteps': 0,
            'failedStep': 1,
            'status': status,
          },
      ]) {
        final app = _Probe()
          ..replace = (t, _) => t == 'execute_action_chain' ? _ok(reply) : null;
        _incomplete(
          await app.run(
            plan: {
              'cases': [
                {
                  'name': 'checked',
                  'steps': [_check],
                  'review': true,
                },
              ],
            },
          ),
        );
      }
    },
  );

  test(
    'partial visual audits, unavailable errors and device changes invalidate a passing flow',
    () async {
      for (final tool in [
        'audit_screen_health',
        'get_errors',
        'get_app_summary',
      ]) {
        final app = _Probe();
        app.replace = (t, _) =>
            t == tool && app.names.contains('execute_action_chain')
            ? switch (t) {
                'get_app_summary' => _summary(device: 'second'),
                'get_errors' => _ok({
                  'status': 'unavailable',
                  'hasErrors': false,
                  'count': 0,
                  'errors': [],
                }),
                _ => _ok({'status': 'partial', 'incomplete': true}),
              }
            : null;
        _incomplete(await app.run());
      }
    },
  );

  test(
    'stale errors before reload are excluded, current exceptions block the feature',
    () async {
      final app = _Probe();
      final errors = <FeatureJson>[
        {'beforeReload': true, 'kind': 'exception', 'message': 'old failure'},
      ];
      app.replace = (t, _) => t == 'get_errors' ? _errors(errors) : null;
      expect((await app.run())['passed'], isTrue);
      errors.add({
        'beforeReload': false,
        'kind': 'overflow',
        'message': 'overflowed by 9 pixels',
      });
      final result = await app.run();
      expect(result['passed'], isFalse);
      expect(result['errors'].single['kind'], 'overflow');
      expect(result['incomplete'], isFalse);
    },
  );

  test(
    'frame gate requires a profile target, a reset and a sufficient stage sample',
    () async {
      final app = _Probe();
      _incomplete(await app.run(plan: _profile));
      expect(app.names, isNot(contains('execute_action_chain')));
      app.build = 'profile';
      app.replace = (t, a) => t == 'profile_frame_budget' && a['reset'] == true
          ? McpAnswer(true, 'unavailable', [])
          : null;
      _incomplete(await app.run(plan: _profile));
      expect(app.names, isNot(contains('execute_action_chain')));
      for (final stats in [
        {..._sample, 'sampleCount': 39},
        {'sampleCount': 40, 'jankPercentage': 0},
      ]) {
        app.replace = (t, a) =>
            t == 'profile_frame_budget' && a.isEmpty ? _frames(stats) : null;
        _incomplete(await app.run(plan: _profile));
      }
    },
  );

  test(
    'measure only between reset and read, with equality allowed at the jank limit',
    () async {
      final app = _Probe()..build = 'profile';
      final result = await app.run(plan: _profile);
      expect(result['passed'], isTrue, reason: '$result');
      expect(result['performance']['highLatencyCount'], 9);
      expect(
        app.names,
        containsAllInOrder([
          'profile_frame_budget',
          'execute_action_chain',
          'profile_frame_budget',
          'audit_screen_health',
        ]),
      );
      expect(
        app.log
            .where((e) => e.tool == 'profile_frame_budget')
            .map((e) => e.args),
        [
          {'reset': true},
          {},
        ],
      );
      app.replace = (t, a) => t == 'profile_frame_budget' && a.isEmpty
          ? _frames({
              ..._sample,
              'jankCount': 3,
              'jankPercentage': 7.5,
              'rasterOverruns': 2,
            })
          : null;
      final failed = await app.run(plan: _profile);
      expect(failed['passed'], isFalse);
      expect(failed['incomplete'], isFalse);
      expect(failed['performance']['jankPercentage'], 7.5);
    },
  );
}
