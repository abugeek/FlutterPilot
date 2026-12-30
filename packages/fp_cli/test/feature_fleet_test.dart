import 'dart:async';
import 'dart:io';

import 'package:flutterpilot_cli/src/feature_agents.dart';
import 'package:flutterpilot_cli/src/feature_probe.dart';
import 'package:flutterpilot_cli/src/feature_store.dart';
import 'package:flutterpilot_cli/src/feature_workflow.dart';
import 'package:flutterpilot_cli/src/learned_design.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final plan = FeaturePlan({
  'id': 'grid',
  'brief': 'Keep the categories readable.',
  'visual': {'checkpoints': true},
  'cases': [
    {
      'name': 'Grid',
      'steps': [
        {
          'tool': 'assert_widget',
          'arguments': {'key': 'tile'},
        },
      ],
    },
  ],
});

const original = 'void main() {}';

// The two workers intentionally use the same local device label. Only the
// session name and app instance distinguish them.
class Phone {
  Phone(this.name, this.source);
  final String name;
  final File source;
  String? instance;
  int restoreCount = 0;
  int prepares = 0;
  final seen = <String>[];
  final requests = <FeatureJson>[];
  final calls = <int, Future<void> Function()>{};
  final counts = <int, Map<String, int>>{
    0: {'textHeight': 1},
  };
  final fail = <int>{0};
  final samples = <int, FeatureJson>{};
  FeatureJson styles({
    String spacing = '12dp',
    String font = '18sp/400',
    String color = '#FF112233',
    int count = 4,
    bool omitType = false,
  }) => {
    'viewport': name == 'small' ? '360x752' : '411x923',
    'truncated': false,
    'rows': [
      for (final (property, value) in [
        ('spacing', spacing),
        if (!omitType) ('type', font),
        ('color', color),
      ])
        {
          'role': 'Grid/Tile/Column (light ltr 16.00)',
          'property': property,
          'value': value,
          'count': count,
          'source': 'lib/main.dart:2:5',
        },
    ],
  };
  final cells = <int, int>{};
  final totals = <int, int>{};
  int? drift, lost, switched, missing;
  bool restore = true;
  Future<FeatureJson> send(FeatureJson q) async {
    requests.add(q);
    final id = instance ?? name;
    if (q['prepare'] == true) {
      prepares++;
      return {
        'ok': true,
        'result': {
          'ready': true,
          'device': 'default',
          'instance': id,
          'app': {'platform': 'android'},
        },
      };
    }
    if (q['expectedInstance'] != id || q['expectedDevice'] != 'default') {
      throw StateError('wrong target');
    }
    if (q['action'] == 'call') {
      restoreCount++;
      return {
        'ok':
            restore &&
            q['tool'] == 'hot_reload' &&
            source.readAsStringSync() == original,
      };
    }
    final n = seen.length;
    seen.add(source.readAsStringSync());
    await calls[n]?.call();
    if (n == lost) throw StateError('Disconnected.');
    final passed = !fail.contains(n);
    final findings = counts[n] ?? {};
    return {
      'ok': true,
      'result': {
        'device': 'default',
        'instance': n == switched ? 'replacement' : id,
        'passed': passed,
        'incomplete': false,
        'cases': {'passed': true, 'completed': 1},
        'visual': {
          'passed': passed,
          'incomplete': false,
          if (q['learn'] == true && samples.containsKey(n))
            'samples': [samples[n]],
          'findings': [
            for (final key in findings.keys)
              {'kind': key, 'severity': passed ? 'advisory' : 'error'},
          ],
          'artifacts': [
            {'id': '$name-$n.png'},
          ],
          'checkpoints': [
            {
              'phase': 'Grid',
              'passed': passed,
              'incomplete': false,
              'states': [
                {
                  'name': 'current',
                  'incomplete': false,
                  'restored': true,
                  if (n != missing) 'issues': findings,
                  'measurements': [
                    {
                      'name': 'current',
                      'anchorVisible': true,
                      if (cells[n] case final int visible)
                        'grid': {'visible': visible, 'total': totals[n] ?? 20},
                      'viewport': name == 'small' ? '360x752' : '411x923',
                      'scale': 1,
                      'inset': 0,
                      'deviceInset': n == drift ? 224 : 0,
                    },
                  ],
                },
              ],
            },
          ],
        },
      },
    };
  }
}

class Team extends FeatureTeam {
  Team(this.source)
    : super({
        'builder': ['unused'],
        'design': ['unused'],
      });
  final File source;
  final proposed = <int>[];
  final reviewed = <FeatureJson>[];
  bool rejectFirst = false;
  @override
  Future<FeatureJson> ask(
    Directory root,
    String role,
    FeatureJson request,
    Duration timeout,
  ) async {
    if (role == 'builder') {
      final index = request['candidate'] as int;
      if (source.readAsStringSync() != original)
        throw StateError('Stacked edits.');
      if (request['evidence']['evidence']['targets'].length != 2)
        throw StateError('Missing baseline.');
      proposed.add(index);
      return {
        'edits': [
          {
            'path': 'lib/main.dart',
            'before': original,
            'after': '$original // $index',
          },
        ],
      };
    }
    reviewed.add(request);
    return {
      'passed': !(rejectFirst && request['attempt'] == 2),
      'findings': ['checked'],
    };
  }
}

void main() {
  late Directory root;
  late File source;
  late Phone small, pixel;
  late Team team;
  late FeatureStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fp-fleet-');
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: grid\n');
    source = File(p.join(root.path, 'lib', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(original);
    small = Phone('small', source);
    pixel = Phone('pixel', source);
    team = Team(source);
    store = FeatureStore(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<FeatureJson> run({
    bool apply = true,
    FeaturePlan? spec,
    bool? compare,
  }) => FeatureWorkflow(
    store,
    small.send,
    sessionName: 'small',
    also: {'pixel': pixel.send},
    apply: apply,
    compareRepairs: compare ?? apply,
    team: apply ? team : null,
    repairs: 2,
  ).run(spec ?? plan);

  test(
    'a secondary failure disqualifies the first repair and both confirm the second',
    () async {
      small.fail.clear();
      small.counts.clear();
      pixel.fail.add(1);
      pixel.counts[1] = {'narrowText': 1};
      final result = await run();
      expect(result['status'], 'passed', reason: result['reason']);
      final comparison = result['comparison'];
      expect(comparison['baselineBySession'], {'small': 0, 'pixel': 1});
      expect(comparison['candidates'][0]['targets']['pixel']['blocking'], [
        'narrowText',
      ]);
      expect(comparison['selected'], 2);
      expect(team.proposed, [1, 2]);
      expect(team.reviewed, hasLength(4));
      expect(
        team
            .reviewed
            .last['evidence']['targets']['pixel']['visual']['artifacts']
            .single['id'],
        'pixel-3.png',
      );
      for (final phone in [small, pixel]) {
        expect(phone.seen, [
          original,
          '$original // 1',
          '$original // 2',
          '$original // 2',
        ]);
        expect(phone.restoreCount, 2);
        expect(
          phone.requests
              .where((q) => q['prepare'] == false)
              .map((q) => q['reload']),
          [false, true, true, true],
        );
      }
      expect(source.readAsStringSync(), '$original // 2');
    },
  );

  test(
    'separate layouts are stable and one target cannot offset a regression elsewhere',
    () async {
      small.counts[0] = {'textHeight': 1, 'offGridSpacing': 6};
      pixel.counts[1] = {'offGridSpacing': 1};
      small.counts[2] = {'offGridSpacing': 3};
      small.counts[3] = {'offGridSpacing': 3};
      final result = await run();
      final c = result['comparison'];
      expect(c['selected'], 2);
      expect(
        c['candidates'][0]['reason'],
        contains('pixel: Grid (current) increased offGridSpacing'),
      );
      expect(c['candidates'][0]['issues'], 1);
      expect(c['candidates'][1]['issues'], 3);
    },
  );
  test(
    'a changed keyboard invalidates even the best patch on confirmation',
    () async {
      pixel.drift = 3;
      final result = await run();
      expect(result['status'], 'failed');
      expect(result['comparison']['selected'], isNull);
      expect(result['comparison']['confirmation']['reason'], contains('pixel'));
      expect(result['rollback']['reloaded'], true);
      expect(source.readAsStringSync(), original);
      expect(pixel.restoreCount, 3);
    },
  );
  test('reject duplicate names and duplicate instances before edits', () async {
    for (final name in ['small', 'SMALL', '../x', '']) {
      expect(
        () => FeatureFleet('small', small.send, {name: pixel.send}),
        throwsFormatException,
      );
    }
    pixel.instance = 'small';
    final result = await run();
    expect(result['reason'], contains('Same app instance'));
    expect(team.proposed, isEmpty);
    expect(small.seen, isEmpty);
    expect(pixel.seen, isEmpty);
    expect(source.readAsStringSync(), original);
  });
  test(
    'cannot use additional sessions for actions or incremental edits',
    () async {
      final typing = FeaturePlan({
        ...plan.data,
        'cases': [
          {
            'name': 'Input',
            'steps': [
              {
                'tool': 'tap_widget',
                'arguments': {'key': 'save'},
              },
              {
                'tool': 'assert_widget',
                'arguments': {'key': 'ok'},
              },
            ],
          },
        ],
      });
      await expectLater(run(apply: false, spec: typing), throwsFormatException);
      await expectLater(run(compare: false), throwsFormatException);
      expect(small.requests, isEmpty);
      expect(pixel.requests, isEmpty);
    },
  );

  test('parallel probes join before rollback and skip lost writers', () async {
    final started = Completer<void>();
    final finish = Completer<void>();
    final lost = Completer<void>();
    small.calls[1] = () async {
      started.complete();
      await finish.future;
    };
    pixel.calls[1] = () async {
      await started.future;
      lost.complete();
    };
    pixel.lost = 1;
    final running = run();
    try {
      await lost.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      expect(source.readAsStringSync(), contains('// 1'));
      expect(small.restoreCount, 0);
    } finally {
      finish.complete();
    }
    final result = await running;
    expect(result['status'], 'incomplete');
    expect(result['reason'], contains('pixel'));
    expect(team.proposed, [1]);
    expect(source.readAsStringSync(), original);
    expect(result['rollback']['targets']['pixel']['skipped'], true);
    expect(result['needsInspection'], true);
    expect(small.restoreCount, 1);
    expect(pixel.restoreCount, 0);
    expect(store.pending, result['run']);
  });
  test('a replacement app never receives a rollback reload', () async {
    pixel.switched = 1;
    final result = await run();
    expect(result['status'], 'incomplete');
    expect(pixel.restoreCount, 0);
    expect(small.restoreCount, 1);
    expect(team.proposed, [1]);
  });
  test('unconfirmed restoration stops the next builder', () async {
    pixel.restore = false;
    final result = await run();
    expect(result['status'], 'incomplete');
    expect(result['rollback']['targets']['pixel']['ok'], false);
    expect(team.proposed, [1]);
    expect(source.readAsStringSync(), original);
  });
  test('without edits all sessions must verify all checkpoints', () async {
    small.fail.clear();
    pixel.fail.clear();
    pixel.missing = 0;
    final result = await run(apply: false);
    expect(result['status'], 'incomplete');
    expect(result['reason'], contains('pixel'));
    expect(team.proposed, isEmpty);
    expect(pixel.restoreCount, 0);
    expect(small.seen, hasLength(1));
  });
  test(
    'a failed visual check still needs complete evidence for rollback',
    () async {
      pixel.fail.add(1);
      pixel.missing = 1;
      final result = await run();
      expect(result['status'], 'incomplete');
      expect(result['reason'], contains('pixel'));
      expect(result['needsInspection'], true);
      expect(team.proposed, [1]);
      expect(small.restoreCount, 1);
      expect(pixel.restoreCount, 0);
      expect(source.readAsStringSync(), original);
    },
  );
  test(
    'oversized evidence retains the compact per-device comparison',
    () => store.exclusive(() async {
      const id = 'run-fleet';
      final comparison = {
        'baselineBySession': {'small': 1, 'pixel': 3},
        'selected': 2,
      };
      store.checkpoint(id, {
        'run': id,
        'comparison': comparison,
        'evidence': 'x' * (1024 * 1024),
      });
      final record = store.readRun(id);
      expect(record['truncated'], true);
      expect(record['comparison'], comparison);
      expect(record.containsKey('evidence'), false);
    }),
  );
  test(
    'two workers omitting the same requested state cannot agree on a pass',
    () async {
      small.fail.clear();
      pixel.fail.clear();
      for (final requirement in [
        {
          'states': ['largeText'],
        },
        {
          'states': ['keyboardOpen'],
        },
        {
          'viewports': ['390x844', '800x900'],
        },
      ]) {
        final result = await run(
          apply: false,
          spec: FeaturePlan({
            ...plan.data,
            'visual': {'checkpoints': true, ...requirement},
          }),
        );
        expect(result['status'], 'incomplete', reason: '$requirement');
        expect(result['reason'], contains('Missing checkpoint evidence'));
      }
    },
  );
  test(
    'a tie prefers retained grid space when no other device loses',
    () async {
      small.cells.addAll({0: 6, 1: 3, 2: 5, 3: 5});
      pixel.cells.addAll({0: 15, 1: 5, 2: 9, 3: 9});
      final result = await run();
      final c = result['comparison'];
      expect(result['status'], 'passed', reason: result['reason']);
      expect(c['baselineGridCells'], 21);
      expect(c['selected'], 2);
      expect(c['candidates'][0]['retainedGridCells'], 8);
      expect(c['candidates'][1]['tieBreak'], 'retainedGridCells');
      expect(c['confirmation']['retainedGridCells'], 14);
    },
  );

  test(
    'a gain on one phone cannot offset a loss on another in a tie',
    () async {
      small.cells.addAll({0: 6, 1: 4, 2: 3, 3: 4});
      pixel.cells.addAll({0: 15, 1: 4, 2: 12, 3: 4});
      final result = await run();
      expect(result['comparison']['selected'], 1);
    },
  );

  for (final cause in [
    'different total',
    'missing',
    'unbounded',
    'extra cells',
    'more issues',
  ]) {
    test('tie cannot reward $cause', () async {
      small.cells.addAll({0: 6, 1: 4, 2: 6, 3: 4});
      if (cause == 'different total') small.totals[2] = 10;
      if (cause == 'missing') small.cells.remove(2);
      if (cause == 'unbounded') small.cells[2] = 100000;
      if (cause == 'extra cells') small.cells.addAll({1: 6, 2: 10, 3: 6});
      if (cause == 'more issues') small.counts[2] = {'textHeight': 1};
      final result = await run();
      expect(result['comparison']['selected'], 1);
    });
  }

  Future<void> withReference() async {
    await store.exclusive(
      () async => DesignMemory(
        store,
      ).save('grid', [small.styles(), pixel.styles()], views: 2),
    );
    for (final phone in [small, pixel]) {
      for (var i = 0; i < 4; i++) {
        phone.samples[i] = phone.styles();
      }
    }
  }

  test(
    'matching a saved role can break a tie after identical grid and issue coverage',
    () async {
      await withReference();
      for (final phone in [small, pixel]) {
        phone.cells.addAll({0: 6, 1: 6, 2: 6, 3: 6});
        phone.samples[1] = phone.styles(spacing: '16dp');
      }
      final result = await run();
      final c = result['comparison'];
      expect(result['status'], 'passed', reason: result['reason']);
      expect(c['selected'], 2);
      expect(c['candidates'][1]['tieBreak'], 'designFit');
      expect(c['confirmation']['designFit'], {'compared': 4, 'differences': 0});
      expect(team.reviewed.last.toString(), isNot(contains('samples:')));
    },
  );

  test('a closer first proposal stays first and is confirmed', () async {
    await withReference();
    small.samples[2] = small.styles(spacing: '16dp');
    final result = await run();
    expect(result['comparison']['selected'], 1);
    expect(result['comparison']['candidates'][1]['keptPriorFor'], 'designFit');
  });

  for (final reason in [
    'new difference',
    'lost measurement',
    'different role',
    'different grid',
    'lost grid',
    'few peers',
    'only color',
    'less capacity',
    'more issues',
  ]) {
    test('design fit cannot reward $reason', () async {
      await withReference();
      small.samples[1] = small.styles(spacing: '16dp', font: '18sp/500');
      switch (reason) {
        case 'new difference':
          pixel.samples[2] = pixel.styles(spacing: '16dp');
        case 'lost measurement':
          pixel.samples.remove(2);
        case 'different role':
          small.samples[2] = small.styles(omitType: true);
        case 'different grid':
          pixel.cells.addAll({0: 6, 1: 6, 2: 6, 3: 6});
          pixel.totals[2] = 21;
        case 'lost grid':
          pixel.cells[0] = 6;
        case 'few peers':
          small.samples[2] = small.styles(count: 2);
        case 'only color':
          small.samples[1] = small.styles(color: '#FF000000');
        case 'less capacity':
          small.cells.addAll({0: 6, 1: 5, 2: 4, 3: 5});
        case 'more issues':
          small.counts[2] = {'textHeight': 1};
      }
      final result = await run();
      expect(result['comparison']['selected'], 1, reason: result['reason']);
      expect(result['comparison']['candidates'][1]['tieBreak'], isNull);
    });
  }

  test(
    'a changed style in confirmation rolls back a decision based on that style',
    () async {
      await withReference();
      pixel.samples[1] = pixel.styles(spacing: '16dp');
      pixel.samples[3] = pixel.styles(spacing: '16dp');
      final result = await run();
      expect(result['status'], 'failed');
      expect(
        result['comparison']['confirmation']['reason'],
        contains('project styles'),
      );
      expect(source.readAsStringSync(), original);
    },
  );

  test(
    'a density experiment cannot disqualify a valid repair needing taller rows',
    () async {
      small.counts[1] = {'gridSpace': 1};
      final result = await run();
      expect(result['comparison']['selected'], 1);
      expect(result['comparison']['candidates'][0]['issues'], 0);
    },
  );

  test('failure to reproduce the selected capacity rolls back', () async {
    small.cells.addAll({0: 6, 1: 3, 2: 5, 3: 4});
    final result = await run();
    expect(result['status'], 'failed');
    expect(
      result['comparison']['confirmation']['reason'],
      contains('grid capacity'),
    );
    expect(source.readAsStringSync(), original);
  });

  test('shared reviewer veto rules out a passing proposal', () async {
    team.rejectFirst = true;
    final result = await run();
    expect(result['comparison']['selected'], 2);
    expect(result['comparison']['candidates'][0]['blocking'], ['design']);
  });
}
