import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/feature_agents.dart';
import 'package:flutterpilot_cli/src/feature_planner.dart';
import 'package:flutterpilot_cli/src/feature_probe.dart';
import 'package:flutterpilot_cli/src/feature_store.dart';
import 'package:flutterpilot_cli/src/feature_workflow.dart';
import 'package:flutterpilot_cli/src/smoke.dart';
import 'package:test/test.dart';

const brief = {'id': 'notes', 'brief': 'Retain a note across launches.'};
const criterion = <String, dynamic>{
  'name': 'Stored title',
  'actions': [
    {'enter': 'title', 'text': 'A1'},
    {'tap': 'Save'},
  ],
  'expect': {'key': 'row.title', 'text': 'A1'},
  'reopen': [
    {'route': '/notes'},
    {'tap': 'Details'},
    {'wait': 'row.title'},
  ],
};
const spec = <String, dynamic>{
  ...brief,
  'criteria': [criterion],
};

void main() {
  late Directory root;
  late FeatureStore store;
  setUp(() {
    root = Directory.systemTemp.createTempSync('fp-criteria-');
    File('${root.path}/pubspec.yaml').writeAsStringSync('name: fixture\n');
    File('${root.path}/lib/main.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    store = FeatureStore(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test(
    'compact criteria compile offline, waiting once for the exact saved label',
    () async {
      final plan = await generatePlan(
        spec,
        store,
        timeout: const Duration(seconds: 1),
        team: FeatureTeam({
          'planner': ['do-not-invoke'],
        }),
      );
      final before = plan.phases.single['steps'] as List;
      final after = plan.readback.phases.single['steps'] as List;
      expect(before.map((s) => s['tool']), [
        'enter_text',
        'tap_widget',
        'wait_for',
        'assert_widget',
      ]);
      expect(after.map((s) => s['tool']), [
        'navigate_to',
        'tap_widget',
        'wait_for',
        'assert_widget',
      ]);
      expect(before.last, after.last);
      expect(plan.controls['tap_widget'], ['Save', 'Details']);
      expect(plan.controls['assert_widget'], ['row.title']);
      expect(jsonEncode(plan.controls), isNot(contains('A1')));
      expect(after.last['arguments'], {
        'key': 'row.title',
        'text': 'A1',
        'exact': true,
      });
      expect(plan.canRepeat, isFalse);
      expect(
        FeaturePlan(jsonDecode(utf8.decode(planBytes(plan)))).data,
        plan.data,
      );
    },
  );

  test(
    'typed planner output is validated and never used as a reviewer',
    () async {
      final file = File('${root.path}/plan.dart');
      file.writeAsStringSync("""
import 'dart:io';
import 'dart:convert';
void main() async {
 final input=jsonDecode(await utf8.decoder.bind(stdin).join());
 if(input['role']!='planner' || input['context']['architecture']==null ||
     input['brief']!='Retain a note across launches.') exit(2);
 stdout.write(r'''${jsonEncode({
        'criteria': [criterion],
      })}''');
}
""");
      final team = FeatureTeam({
        'planner': [Platform.resolvedExecutable, file.path],
        'testing': ['reviewer'],
      });
      expect(team.reviewers, ['testing']);
      final plan = await generatePlan(
        brief,
        store,
        team: team,
        timeout: const Duration(seconds: 20),
      );
      expect(plan.data, compileCriteria(spec).data);
      file.writeAsStringSync(
        """import 'dart:io';void main(){stdout.write('{"criteria":[],"edits":[]}');}""",
      );
      await expectLater(
        generatePlan(
          brief,
          store,
          team: team,
          timeout: const Duration(seconds: 20),
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'reject writes on readback, ambiguous criteria, empty values and executable metadata',
    () {
      for (final invalid in [
        {...spec, 'team': 'untrusted'},
        {
          ...spec,
          'criteria': [criterion, criterion],
        },
        for (final change in [
          {
            'expect': {'key': 'row.title', 'text': ''},
          },
          {
            'reopen': [
              {'enter': 'title', 'text': 'A1'},
            ],
          },
          {
            'actions': [
              {'tap': 'save', 'x': 3},
            ],
          },
          {
            'actions': [
              {'launch_app': true},
            ],
          },
          {
            'actions': [
              {'tap': 42},
            ],
          },
        ])
          {
            ...brief,
            'criteria': [
              {...criterion, ...change},
            ],
          },
      ]) {
        expect(() => compileCriteria(invalid), throwsFormatException);
      }
    },
  );

  test('a hand-edited readback cannot alter or weaken the assertion', () {
    for (final mutation in [
      'key',
      'text',
      'exact',
      'name',
      'settings',
      'enter',
      'retry',
    ]) {
      final plan = jsonDecode(jsonEncode(compileCriteria(spec).data));
      final phase = plan['afterRestart'].single;
      switch (mutation) {
        case 'name':
          phase['name'] = 'other';
        case 'settings':
          phase['settings'] = {'theme': 'dark'};
        case 'retry':
          phase['retry'] = {'steps': phase['steps']};
        case 'enter':
          phase['steps'][0] = {
            'tool': 'enter_text',
            'arguments': {'key': 'row.title', 'text': 'A1'},
          };
        case 'exact':
          phase['steps'].last['arguments']['exact'] = false;
        default:
          phase['steps'].last['arguments'][mutation] = 'wrong';
      }
      expect(() => FeaturePlan(plan), throwsFormatException, reason: mutation);
    }
  });

  for (final name in ['converter-filter', 'notive-folder', 'category-views']) {
    test('Android $name plan checks all cases and large text', () {
      final plan = FeaturePlan(
        jsonDecode(
          File('../../docs/fixtures/$name-plan.json').readAsStringSync(),
        ),
      );
      expect(plan.phases, hasLength(3));
      expect(plan.checkpoints, hasLength(3));
      expect(plan.visual['checkpoints'].values.last['states'], ['largeText']);
    });
  }

  test('CLI reports planner usage separately from the runnable plan', () async {
    final out = File('${root.path}/out.json');
    final input = File('${root.path}/brief.json')
      ..writeAsStringSync(jsonEncode(brief));
    final script = File('${root.path}/planner.dart')
      ..writeAsStringSync("""
import 'dart:io';
import 'dart:convert';
void main() async {
  final req = jsonDecode(await utf8.decoder.bind(stdin).join());
  if (req['reportUsage'] != true || req['role'] != 'planner') exit(2);
  stdout.write(r'''${jsonEncode({
        'criteria': [criterion],
        'usage': {'inputTokens': 100, 'outputTokens': 40},
      })}''');
}
""");
    final team = File('${root.path}/team.json')
      ..writeAsStringSync(
        jsonEncode({
          'planner': [Platform.resolvedExecutable, script.path],
        }),
      );
    final result = await Process.run(Platform.resolvedExecutable, [
      'bin/fp.dart',
      'feature',
      'plan',
      input.path,
      '-p',
      root.path,
      '--team',
      team.path,
      '--out',
      out.path,
      '--agent-stats',
      '--json',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr} ${result.stdout}');
    final stats = jsonDecode(result.stdout)['agentStats'];
    expect(stats['totalTokens'], 140);
    expect(stats['byCall'].single['role'], 'planner');
    expect(jsonDecode(out.readAsStringSync()), compileCriteria(spec).data);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('CLI writes a usable plan once and refuses to overwrite it', () async {
    final out = File('${root.path}/out.json');
    final input = File('${root.path}/criteria.json')
      ..writeAsStringSync(jsonEncode(spec));
    Future<ProcessResult> invoke() => Process.run(Platform.resolvedExecutable, [
      'bin/fp.dart',
      'feature',
      'plan',
      input.path,
      '-p',
      root.path,
      '--out',
      out.path,
      '--json',
    ]);
    final result = await invoke();
    expect(result.exitCode, 0, reason: '${result.stderr} ${result.stdout}');
    expect(jsonDecode(result.stdout)['requiresRestart'], true);
    expect(jsonDecode(out.readAsStringSync()), compileCriteria(spec).data);
    out.writeAsStringSync('preserve');
    expect((await invoke()).exitCode, isNot(0));
    expect(out.readAsStringSync(), 'preserve');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'a failed persistence check rolls back once on the new process',
    () async {
      final builder = File('${root.path}/builder.dart')
        ..writeAsStringSync("""
import 'dart:io';
import 'dart:convert';
Future<void> main()async{
 final req=jsonDecode(await utf8.decoder.bind(stdin).join());
 if(req['phase']!='implement' || req['controls']['tap_widget'].last!='Details') exit(2);
 stdout.write('{"edits":[{"path":"lib/main.dart","before":"void main() {}","after":"void main() { return; }"}]}');
}
""");
      final log = <FeatureJson>[];
      Future<FeatureJson> request(FeatureJson msg) async {
        log.add(msg);
        final after = msg['restart'] == true;
        if (msg['action'] == 'call') return {'ok': true};
        return {
          'ok': true,
          'result': {
            'instance': after ? 'new' : 'old',
            'device': after ? 'windows' : 'default',
            if (msg['prepare'] == true) ...{
              'ready': true,
              'restartDevice': 'windows',
            },
            if (after) ...{'restarted': true, 'previousInstance': 'old'},
            'passed': !after,
            'incomplete': false,
          },
        };
      }

      final result = await FeatureWorkflow(
        store,
        request,
        restart: true,
        implement: true,
        apply: true,
        repeatCases: true,
        repairs: 3,
        team: FeatureTeam({
          'builder': [Platform.resolvedExecutable, builder.path],
        }),
      ).run(compileCriteria(spec));
      expect(result['status'], 'failed', reason: '$result');
      expect(result['rollback']['reloaded'], true);
      expect(log.where((m) => m['restart'] == true).length, 1);
      expect(log.last['expectedInstance'], 'new');
      expect(log.last['expectedDevice'], 'windows');
      expect(log.last['tool'], 'hot_reload');
      expect(
        File('${root.path}/lib/main.dart').readAsStringSync(),
        'void main() {}',
      );
      expect(store.pending, isNull);
    },
  );

  test(
    'a stale writer or an unproven process switch sends no UI checks',
    () async {
      for (final failure in [
        'writer',
        'app',
        'same',
        'device',
        'stale',
        'timeout',
        'legacy',
      ]) {
        final log = <String>[];
        Future<McpAnswer> call(String name, FeatureJson args) async {
          log.add(name);
          if (name == 'list_connected_devices') {
            return McpAnswer(false, '', [], {
              'writer': failure == 'writer' ? 'not held' : 'writer',
              'device': 'default',
              'instance': failure == 'app' ? 'other' : 'old',
              'guardedRelaunch': failure != 'legacy',
            });
          }
          if (name == 'launch_app') {
            expect(args, {
              'project': root.path,
              'guardInstance': 'old',
              'relaunch': true,
            });
            return McpAnswer(false, '', [], {
              'restarted': failure != 'timeout',
              'instance': failure == 'same' ? 'old' : 'new',
              'device': failure == 'device' ? 'other' : 'windows',
              'previousInstance': failure == 'stale' ? 'other' : 'old',
            });
          }
          fail('Unexpected command $name');
        }

        final result = await restartFeature(
          compileCriteria(spec),
          call: call,
          tools: () async => {},
          project: (_) => {},
          root: root.path,
          instance: 'old',
          device: 'default',
          restartDevice: 'windows',
        );
        expect(result['incomplete'], isTrue);
        expect(log, [
          'list_connected_devices',
          if (!['writer', 'app', 'legacy'].contains(failure)) 'launch_app',
        ]);
      }
    },
  );

  for (final outcome in [
    'passed',
    'failed',
    'lost',
    'same',
    'before',
    'unsupported',
  ]) {
    test('restart lifecycle: $outcome', () async {
      final log = <String>[];
      Future<FeatureJson> request(FeatureJson msg) async {
        final after = msg['restart'] == true;
        final prepare = msg['prepare'] == true;
        log.add(
          prepare
              ? 'prepare'
              : after
              ? 'readback'
              : 'save',
        );
        if (after) {
          expect(msg['expectedInstance'], 'old');
          expect(msg['restartDevice'], 'windows');
          if (outcome == 'lost') throw StateError('disconnected');
        }
        return {
          'ok': true,
          'result': {
            if (prepare) ...{
              'ready': true,
              if (outcome != 'unsupported') 'restartDevice': 'windows',
            },
            'instance': after && outcome != 'same' ? 'new' : 'old',
            'device': after ? 'windows' : 'default',
            if (after) ...{'previousInstance': 'old', 'restarted': true},
            'passed': after ? outcome != 'failed' : outcome != 'before',
            'incomplete': false,
          },
        };
      }

      final plan = compileCriteria(spec);
      await expectLater(
        FeatureWorkflow(store, request).run(plan),
        throwsFormatException,
      );
      expect(log, isEmpty);
      final result = await FeatureWorkflow(
        store,
        request,
        restart: true,
        repeatCases: true,
      ).run(plan);
      expect(log, [
        'prepare',
        if (outcome != 'unsupported') 'save',
        if (!['before', 'unsupported'].contains(outcome)) 'readback',
      ]);
      expect(result['status'], switch (outcome) {
        'failed' || 'before' => 'failed',
        'passed' => 'passed',
        _ => 'incomplete',
      });
      expect(store.pending != null, ['lost', 'same'].contains(outcome));
    });
  }
}
