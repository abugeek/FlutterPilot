import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/feature_agents.dart';
import 'package:flutterpilot_cli/src/feature_planner.dart';
import 'package:flutterpilot_cli/src/feature_probe.dart';
import 'package:flutterpilot_cli/src/feature_store.dart';
import 'package:flutterpilot_cli/src/feature_workflow.dart';
import 'package:flutterpilot_cli/src/learned_design.dart';
import 'package:flutterpilot_cli/src/smoke.dart';
import 'package:test/test.dart';

const role = 'List/UnitWidget/Padding/Row (light ltr 16.00)';
const pad = '[15,8,15,8]';
const other = '[16,8,16,8]';
FeatureJson item({
  String name = role,
  String property = 'padding',
  String value = pad,
  int count = 4,
  String source = 'lib/row.dart:14:7',
}) => {
  'role': name,
  'property': property,
  'value': value,
  'count': count,
  'source': source,
  'text': 'never persist this',
  'key': 'private-id',
  'extra': {'content': 'app data'},
};
FeatureJson frame(List<FeatureJson> rows, {String viewport = '360x752'}) => {
  'rows': rows,
  'viewport': viewport,
  'truncated': false,
  'route': '/private',
  'preview': 'private.png',
};
FeatureJson evidence(String value) => {
  'passed': true,
  'incomplete': false,
  'visual': <String, dynamic>{
    'passed': true,
    'incomplete': false,
    'samples': [
      frame([item(value: value)]),
    ],
    'findings': [],
  },
};

class Team extends FeatureTeam {
  Team()
    : super({
        'planner': ['unused'],
        'builder': ['unused'],
        'design': ['unused'],
      });
  final inputs = <String, FeatureJson>{};
  bool approve = true;
  @override
  Future<FeatureJson> ask(
    Directory root,
    String role,
    FeatureJson request,
    Duration timeout,
  ) async {
    inputs[role] = request;
    if (role == 'planner')
      return {
        'criteria': [
          {
            'name': 'Check',
            'actions': [],
            'expect': {'key': 'total', 'text': '123'},
          },
        ],
      };
    if (role == 'builder')
      return {
        'edits': [
          {'path': 'lib/other.dart', 'before': 'old', 'after': 'new'},
        ],
      };
    return {'passed': approve, 'findings': []};
  }
}

void main() {
  late Directory root;
  late FeatureStore store;
  late DesignMemory memory;
  late Team team;
  late File sources, theme, otherFile;
  late List<FeatureJson> calls;
  setUp(() async {
    root = Directory.systemTemp.createTempSync('fp-design-');
    File file(String name, String body) => File('${root.path}/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(body);
    file('pubspec.yaml', 'name: sample');
    theme = file('lib/theme.dart', 'light');
    sources = file('lib/row.dart', 'row');
    otherFile = file('lib/other.dart', "const label = 'old';");
    store = FeatureStore(root);
    memory = DesignMemory(store);
    team = Team();
    calls = [];
    await store.exclusive(() async {});
  });
  tearDown(() => root.deleteSync(recursive: true));
  void save(String id, [String value = pad]) => memory.save(id, [
    frame([item(value: value)]),
  ]);
  final plan = FeaturePlan({
    'id': 'amount',
    'brief': 'Add the amount.',
    'focus': 'UnitWidget',
    'visual': {'learn': 'off'},
    'cases': [
      {
        'name': 'result',
        'steps': [
          {
            'tool': 'assert_widget',
            'arguments': {'key': 'total'},
          },
        ],
      },
    ],
  });
  Future<FeatureJson> request(FeatureJson input) async {
    calls.add(input);
    if (input['action'] == 'call') return {'ok': true};
    return {
      'ok': true,
      'result': {
        'instance': 'one',
        'device': 'phone',
        'ready': true,
        if (input['prepare'] == false) ...evidence(other),
      },
    };
  }

  test(
    'saves only repeated, source-backed style tokens and resolves them offline',
    () {
      memory.save('first', [
        frame([
          item(),
          item(
            name: 'Row/Text (dark ltr 16.00)',
            value: '14sp/400',
            property: 'type',
          ),
          item(
            name: 'Row/Gap (dark ltr 16.00)',
            property: 'gap',
            value: '8dp',
            count: 2,
          ),
          item(name: 'Row/Padding (dark ltr 16.00)', value: 'private'),
          item(
            name: 'Row/Field (dark ltr 16.00)',
            source: '/tmp/anything.dart:1:2',
          ),
          item(name: 'Row/Other (dark ltr 16.00)'),
          item(name: 'Row/Other (dark ltr 16.00)', value: other, count: 1),
        ]),
      ]);
      final fresh = DesignMemory(FeatureStore(root)).recall();
      expect(fresh.summary['available'], 2);
      final bytes = jsonEncode(store.readDesigns());
      for (final text in [
        'private',
        'never persist',
        'app data',
        '/tmp/',
        'route',
        'preview',
        root.path,
      ]) {
        expect(bytes, isNot(contains(text)));
      }
      expect(fresh.summary['patterns'].first['source'], 'lib/row.dart:14:7');
      memory.forget('first');
      expect(memory.recall().exists, false);
    },
  );
  test('replacing one name never adds votes and disagreements abstain', () {
    save('a');
    save('a');
    save('b');
    expect(memory.recall().summary['patterns'].single['references'], 2);
    save('c', other);
    expect(memory.recall().summary['conflicts'], 1);
    expect(memory.recall().active, false);
    memory.forget('c');
    expect(memory.recall().active, true);
  });
  test(
    'scope, source, pubspec and lock invalidate. Unrelated edits do not',
    () {
      memory.save('grid', [
        frame([item()]),
      ], scope: 'lib/theme.dart');
      otherFile.writeAsStringSync('changed');
      expect(memory.recall().active, true);
      for (final file in [
        theme,
        sources,
        File('${root.path}/pubspec.yaml'),
        File('${root.path}/pubspec.lock'),
      ]) {
        final old = file.existsSync() ? file.readAsBytesSync() : null;
        file.writeAsStringSync('changed');
        final lib = memory.recall();
        expect(lib.active, false);
        expect(lib.screens.single['stale'], true);
        if (old == null) {
          file.deleteSync();
        } else {
          file.writeAsBytesSync(old);
        }
        expect(memory.recall().active, true);
      }
      sources.deleteSync();
      expect(memory.recall().active, false);
    },
  );
  test('strict screen boundaries and source guards preserve prior records', () {
    save('grid');
    for (final samples in [
      [
        frame([item()])..['truncated'] = true,
      ],
      [
        frame([item(count: 2)]),
      ],
      [
        frame([item(source: 'lib/../row.dart:1:2')]),
      ],
      [
        frame([item(name: 'secret phrase')]),
      ],
      [
        frame([item(value: 'bearer abc')]),
      ],
      [
        frame([item()]),
        frame([item()]),
      ],
    ]) {
      expect(
        () => memory.save('grid', samples),
        throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
      );
    }
    expect(
      () => memory.save('../invalid', [
        frame([item()]),
      ]),
      throwsFormatException,
    );
    expect(memory.recall().summary['patterns'].single['value'], pad);
  });
  test('limit names, replace at the limit, free space by forgetting', () {
    for (var i = 0; i < 12; i++) {
      save('name$i');
    }
    expect(() => save('extra'), throwsFormatException);
    save('name2');
    memory.forget('name2');
    save('extra');
    expect(memory.recall().screens, hasLength(12));
  });
  test(
    'rank by focus, withhold conflicts, respect explicit and live rules',
    () {
      memory.save('grid', [
        frame([
          item(),
          for (var i = 0; i < 9; i++)
            item(
              name: 'Title$i/Text (dark ltr 16.00)',
              property: 'type',
              value: '14sp/500',
              count: 8,
            ),
        ]),
      ]);
      final learned = memory.recall(focus: 'UnitWidget');
      expect(learned.summary['patterns'], hasLength(6));
      expect(learned.summary['patterns'].first['role'], role);
      expect(
        memory
            .recall(
              spec: {
                'fontSizes': [12],
              },
            )
            .summary['available'],
        1,
      );
      expect(
        memory.recall(id: 'grid').describe(all: true)['patterns'],
        hasLength(10),
      );
      learned.deferTo([
        frame([item(value: other), item()]),
      ]);
      expect(learned.summary['available'], 9);
    },
  );
  test('identity includes viewport, theme, direction, size and role', () {
    save('grid');
    final learned = memory.recall();
    for (final row in [
      item(name: role.replaceFirst('ltr', 'rtl')),
      item(name: role.replaceFirst('light', 'dark')),
      item(name: role.replaceFirst('16.00', '32.00')),
      item(name: 'Other/Row (light ltr 16.00)'),
    ]) {
      final result = evidence(other);
      result['visual']['samples'] = [
        frame([row]),
      ];
      learned.compare(result);
      expect(result['visual']['designMemory'], isNull);
    }
    final wide = evidence(other);
    wide['visual']['samples'] = [
      frame([item(value: other)], viewport: '840x800'),
    ];
    learned.compare(wide);
    expect(wide['visual']['designMemory'], isNull);
  });
  test(
    'planner, builder and reviewer get an offline example before editing. Drift stays advisory',
    () async {
      save('grid');
      await generatePlan(
        {'id': 'amount', 'brief': 'Check an amount.'},
        store,
        team: team,
        timeout: const Duration(seconds: 2),
      );
      final r = await FeatureWorkflow(
        store,
        request,
        apply: true,
        implement: true,
        team: team,
        repairs: 0,
      ).run(plan);
      expect(r['status'], 'passed', reason: r['reason']);
      expect(team.inputs.keys, containsAll(['planner', 'builder', 'design']));
      for (final role in team.inputs.values) {
        expect(role['designMemory']['patterns'].single['value'], pad);
      }
      final v = team.inputs['design']!['evidence']['visual'];
      expect(v['samples'], isNull);
      expect(v['designMemory'], {'compared': 1, 'differences': 1});
      expect(v['findings'].single, containsPair('kind', 'projectStyleDrift'));
      expect(v['findings'].single['severity'], 'advisory');
      expect(otherFile.readAsStringSync(), "const label = 'new';");
      expect(calls, hasLength(2));
      expect(calls.first['learn'], isNull);
      expect(calls.last['learn'], true);
    },
  );
  test('absent or disabled library never requests a style sample', () async {
    for (final disabled in [false, true]) {
      calls.clear();
      if (disabled) save('grid');
      final r = await FeatureWorkflow(
        store,
        request,
        useDesignMemory: !disabled,
      ).run(plan);
      expect(r['status'], 'passed');
      expect(r['designMemory'], isNull);
      expect(calls.every((q) => !q.containsKey('learn')), true);
    }
  });
  test('only the last passing result can replace a reference', () async {
    save('grid');
    team.approve = false;
    final run = FeatureWorkflow(store, request, saveDesign: 'grid', team: team);
    final failure = await run.run(plan);
    expect(failure['status'], 'failed');
    expect(failure['savedDesign'], isNull);
    expect(memory.recall().summary['patterns'].single['value'], pad);
    team.approve = true;
    final success = await run.run(plan);
    expect(success['status'], 'passed');
    expect(success['savedDesign']['saved'], true);
    expect(memory.recall().summary['patterns'].single['value'], other);
  });
  test(
    'missing measurements preserve a passed run and an existing reference',
    () async {
      save('grid');
      final r = await FeatureWorkflow(store, (q) async {
        final r = await request(q);
        r['result']['visual']?.remove('samples');
        return r;
      }, saveDesign: 'grid').run(plan);
      expect(r['passed'], true);
      expect(r['savedDesign']['saved'], false);
      expect(memory.recall().summary['patterns'].single['value'], pad);
      expect(calls, hasLength(2));
    },
  );
  test('untrusted or corrupt stored samples cannot supply guidance', () async {
    save('grid');
    final bad = store.readDesigns();
    bad['screens']['grid']['frames'][0]['rows'][0]['role'] = 'private value';
    store.writeDesigns(bad);
    expect(() => memory.recall(), throwsFormatException);
    final r = await FeatureWorkflow(store, request, team: team).run(plan);
    expect(r['passed'], true);
    expect(r['designMemoryUnavailable'], true);
    expect(team.inputs['design']!['designMemory'], isNull);
  });
  test(
    'an exact component focus keeps related tokens and skips unrelated screens',
    () {
      final unrelated = item(
        name: 'Category/Grid/Column (light ltr 16.00)',
        property: 'spacing',
        value: '12dp',
      );
      final color = item(
        name: 'Unit/Text (light ltr 16.00)',
        property: 'color',
        value: '#FF171717',
      );
      memory.save('grid', [
        frame([unrelated]),
      ]);
      memory.save('length', [
        frame([item(), color]),
      ]);
      expect(memory.recall(focus: 'UnitWidget').summary['available'], 2);
      expect(memory.recall(focus: 'Grid').summary['available'], 1);
      expect(memory.recall(focus: 'NewPage').summary['available'], 3);
      memory.save('second', [
        frame([item(value: other)]),
      ]);
      expect(memory.recall(focus: 'UnitWidget').summary['conflicts'], 1);
    },
  );

  test('a stored design never crosses project roots', () {
    save('grid');
    final second = Directory('${root.path}/second')..createSync();
    expect(DesignMemory(FeatureStore(second)).recall().exists, false);
  });

  test(
    'a capture checks route, app, current viewport and worker lease',
    () async {
      Future<FeatureJson> capture(String change) {
        var summaries = 0;
        return captureDesign((tool, args) async {
          McpAnswer reply(FeatureJson data, [String text = '']) =>
              McpAnswer(false, text, [], data);
          if (tool == 'get_app_summary') {
            final after = summaries++ != 0;
            return reply({
              'connected': true,
              'device': 'd',
              'platform': 'android',
              'buildMode': change == 'profile' ? 'profile' : 'debug',
              'route': after && change == 'route' ? '/other' : '/account',
            }, change == 'stale' ? '• Code: hot reload needed' : '');
          }
          if (tool == 'list_connected_devices') {
            return reply({
              'device': 'd',
              'writer': change == 'lost' ? 'observer' : 'writer',
              'instance': change == 'changed' && args['writer'] == 'status'
                  ? 'other'
                  : 'initial',
            });
          }
          expect(tool, 'audit_screen_health');
          expect(args, {'condition': 'current', 'conventions': true});
          return reply({
            'status': 'ok',
            'audited': 1,
            'restored': change != 'restore',
            'incomplete': false,
            'failed': 0,
            'skipped': 0,
            'loading': change == 'loading',
            'conditions': [
              {
                'name': 'current',
                'viewport': change == 'resized' ? '390x810' : '360x752',
              },
            ],
            'conventions': [
              frame([item()]),
            ],
            'unrelated': 'discard',
          });
        });
      }

      final ok = await capture('safe');
      expect(ok.keys, unorderedEquals(['ok', 'samples']));
      for (final change in [
        'lost',
        'changed',
        'stale',
        'loading',
        'resized',
        'route',
        'restore',
        'profile',
      ]) {
        final failed = await capture(change);
        expect(failed['ok'], false, reason: change);
        expect(failed, isNot(contains('samples')));
      }
    },
  );

  test(
    'save requires one complete source-backed grid at every requested size',
    () {
      final wide = frame([item(value: other)], viewport: '800x900');
      memory.save('grid', [
        frame([item()]),
        wide,
      ], views: 2);
      expect(memory.recall().summary['available'], 2);
      expect(memory.recall().summary['conflicts'], 0);
      expect(() => memory.save('grid', [wide], views: 2), throwsStateError);
      expect(memory.recall().summary['available'], 2);
    },
  );

  test(
    'design memory cannot make a shared verdict fail or mix phone samples',
    () async {
      save('existing');
      final checkpoint = FeaturePlan({
        ...plan.data,
        'visual': {'checkpoints': true},
      });
      Future<FeatureJson> phone(
        FeatureJson q,
        String id,
        String padding,
      ) async {
        final result = await request(q);
        final data = result['result'];
        data['instance'] = id;
        if (q['prepare'] == true) return result;
        expect(q['learn'], true);
        data['cases'] = {'passed': true, 'completed': 1};
        data['visual']['samples'] = [
          frame([item(value: padding)]),
        ];
        data['visual']['checkpoints'] = [
          {
            'phase': 'result',
            'incomplete': false,
            'states': [
              {
                'name': 'current',
                'restored': true,
                'incomplete': false,
                'issues': {},
                'measurements': [
                  {
                    'name': 'current',
                    'anchorVisible': true,
                    'viewport': '360x752',
                    'scale': 1,
                    'inset': 0,
                    'deviceInset': 0,
                  },
                ],
              },
            ],
          },
        ];
        return result;
      }

      final run = await FeatureWorkflow(
        store,
        (q) => phone(q, 'first', other),
        sessionName: 'one',
        also: {'two': (q) => phone(q, 'second', pad)},
        saveDesign: 'grid',
      ).run(checkpoint);
      expect(run['passed'], true, reason: run['reason']);
      final targets = run['attempts'].single['evidence']['targets'];
      expect(targets['one']['visual']['designMemory']['differences'], 1);
      expect(targets['two']['visual']['designMemory']['differences'], 0);
      expect(
        memory.recall(id: 'grid').summary['patterns'].single['value'],
        other,
      );
    },
  );
}
