import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutterpilot_cli/src/feature_agents.dart';
import 'package:flutterpilot_cli/src/feature_probe.dart';
import 'package:flutterpilot_cli/src/feature_store.dart';
import 'package:flutterpilot_cli/src/feature_workflow.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

FeaturePlan plan({bool typing = false}) => FeaturePlan({
  'id': 'check',
  'brief': 'Verify a label',
  'cases': [
    {
      'name': 'save',
      'steps': [
        if (typing)
          {
            'tool': 'enter_text',
            'arguments': {'key': 'Title', 'text': 'value'},
          },
        {
          'tool': 'assert_widget',
          'arguments': {'text': 'Done'},
        },
      ],
    },
  ],
});

FeatureJson edit(String before, String after) => {
  'path': 'lib/main.dart',
  'before': before,
  'after': after,
};

class FakeTeam extends FeatureTeam {
  FakeTeam(this.reply, {bool review = false, super.stats})
    : super({
        'builder': ['unused'],
        if (review) 'design': ['unused'],
        if (review) 'testing': ['unused'],
      });
  final FeatureJson Function(String, FeatureJson) reply;
  @override
  Future<FeatureJson> ask(
    Directory root,
    String role,
    FeatureJson request,
    Duration timeout,
  ) async => reply(role, request);
}

class LayoutTeam extends FeatureTeam {
  LayoutTeam(this.respond)
    : super({
        for (final role in ['builder', 'layout', 'critique', 'design'])
          role: ['unused'],
      });
  final FeatureJson Function(String, FeatureJson) respond;
  @override
  Future<FeatureJson> ask(
    Directory root,
    String role,
    FeatureJson request,
    Duration timeout,
  ) async => respond(role, request);
}

class App {
  final log = <FeatureJson>[];
  bool ok = false, incomplete = false, changed = false, disconnect = false;
  int get checks => log
      .where((s) => s['action'] == 'feature' && s['prepare'] == false)
      .length;
  Future<FeatureJson> request(FeatureJson body) async {
    log.add(body);
    if (body['prepare'] == true) {
      return {
        'ok': true,
        'result': {
          'ready': true,
          'instance': 'abc',
          'device': 'd',
          'app': {'connected': true},
          if (body['inspectScreen'] == true)
            'screenReview': {'complete': true, 'audited': 1},
          'references': [],
        },
      };
    }
    expect(body['expectedInstance'], 'abc');
    expect(body['expectedDevice'], 'd');
    if (body['action'] == 'call') return {'ok': true};
    if (disconnect) throw StateError('connection lost');
    return {
      'ok': true,
      'result': {
        'instance': changed ? 'elsewhere' : 'abc',
        'device': 'd',
        'passed': ok,
        'incomplete': incomplete,
        'visual': {
          'findings': ok ? [] : ['mismatch'],
        },
      },
    };
  }
}

void main() {
  late Directory root;
  late File source;
  late FeatureStore store;
  late App app;
  setUp(() {
    root = Directory.systemTemp.createTempSync('fp-workflow-');
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: mock\n');
    source = File(p.join(root.path, 'lib', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    app = App();
    store = FeatureStore(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test(
    'a design revision happens before the first edit and keeps reviews independent',
    () async {
      final calls = <String>[];
      app.ok = true;
      final team = LayoutTeam((role, input) {
        calls.add(role);
        if (role != 'design') {
          expect(source.readAsStringSync(), 'void main() {}');
          expect(input['preparation']['transitions'], ['edit → check']);
          expect(input['preparation']['screenReview'], {
            'complete': true,
            'audited': 1,
          });
          expect(app.checks, 0);
        }
        switch (role) {
          case 'layout':
            final again = calls.length > 1;
            if (again) {
              expect(input['previousLayout']['responsive'], 'fixed');
              expect(input['feedback'], ['Allow wrapping']);
            }
            return {
              'hierarchy': 'title',
              'responsive': again ? 'wrap' : 'fixed',
              'states': 'edit',
            };
          case 'critique':
            expect(input.containsKey('feedback'), isFalse);
            final ok = input['layout']['responsive'] == 'wrap';
            return {
              'passed': ok,
              'findings': [if (!ok) 'Allow wrapping'],
            };
          case 'builder':
            expect(input['approvedLayout']['responsive'], 'wrap');
            return {
              'edits': [edit('void main() {}', 'void main() { return; }')],
            };
          default:
            expect(input['approvedLayout']['responsive'], 'wrap');
            return {'passed': true, 'findings': []};
        }
      });
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        implement: true,
        repairs: 0,
      ).run(plan(typing: true));
      expect(result['passed'], isTrue, reason: jsonEncode(result));
      expect(calls, [
        'layout',
        'critique',
        'layout',
        'critique',
        'builder',
        'design',
      ]);
      expect(result['layoutReviews'], hasLength(2));
      expect(result['attempts'], hasLength(1));
      expect(app.checks, 1);
    },
  );

  test(
    'two rejected layouts stop before code, reload or verification',
    () async {
      final team = LayoutTeam((role, input) {
        if (role == 'layout')
          return {
            'hierarchy': 'title',
            'responsive': 'fixed',
            'states': 'edit',
          };
        expect(role, 'critique');
        return {
          'passed': false,
          'findings': ['No scroll path'],
        };
      });
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        implement: true,
      ).run(plan());
      expect(result['status'], 'failed');
      expect(result['attempts'], isEmpty);
      expect(result['layoutReviews'], hasLength(2));
      expect(result['lastStage'], 'critique');
      expect(source.readAsStringSync(), 'void main() {}');
      expect(app.log, hasLength(1));
      expect(store.pending, isNull);
    },
  );

  test(
    'a layout role cannot change files and continue to the builder',
    () async {
      final team = LayoutTeam((role, input) {
        expect(role, 'layout');
        source.writeAsStringSync('void main() { /* external change */ }');
        return {'hierarchy': 'title', 'responsive': 'wrap', 'states': 'edit'};
      });
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        implement: true,
      ).run(plan());
      expect(result['status'], 'incomplete');
      expect(result['reason'], contains('source changed'));
      expect(result['attempts'], isEmpty);
      expect(source.readAsStringSync(), contains('external change'));
    },
  );

  test('layout and critique must be paired with a builder', () {
    for (final missing in ['layout', 'critique', 'builder']) {
      expect(
        () => FeatureTeam({
          for (final role in ['layout', 'critique', 'builder'])
            if (role != missing) role: ['ignored'],
        }),
        throwsFormatException,
      );
    }
  });

  test(
    'only text-entry builders get field advice before the first edit',
    () async {
      final steps = [
        {
          'tool': 'enter_text',
          'arguments': {'key': 'Title', 'text': 'private-fixture-value'},
        },
        {
          'tool': 'fill_form',
          'arguments': {
            'fields': {'title': 'private-fixture-value'},
          },
        },
        {
          'tool': 'tap_widget',
          'arguments': {'key': 'Save'},
        },
      ];
      for (final step in steps) {
        final data = plan().data;
        (data['cases'].single['steps'] as List).insert(0, step);
        final roles = <String>[];
        final team = FakeTeam((role, request) {
          roles.add(role);
          expect(jsonEncode(request), isNot(contains('private-fixture-value')));
          if (role == 'builder' && step['tool'] != 'tap_widget') {
            expect(
              request['fieldGuidance'],
              contains('InputDecoration.labelText'),
            );
            expect(request['fieldGuidance'], contains('whitespace-only'));
          } else {
            expect(request.containsKey('fieldGuidance'), isFalse);
          }
          if (role == 'builder') {
            return {
              'edits': [edit('void main() {}', 'void main() { return; }')],
            };
          }
          return {'passed': true, 'findings': []};
        }, review: true);
        app.ok = true;
        final result = await FeatureWorkflow(
          store,
          app.request,
          team: team,
          implement: true,
          apply: true,
          repairs: 0,
        ).run(FeaturePlan(data));
        expect(result['passed'], isTrue, reason: jsonEncode(result));
        expect(roles, unorderedEquals(['builder', 'design', 'testing']));
        source.writeAsStringSync('void main() {}');
      }
    },
  );

  test(
    'builder and reviewers see the same pre-edit source conventions',
    () async {
      const row = 'Row(spacing:8,children:[])';
      final rows = List.filled(3, row).join(',');
      source.writeAsStringSync(
        "import 'package:flutter/material.dart';\nWidget f()=>Column(children:[$rows]);",
      );
      final roles = <String>{};
      final team = FakeTeam((role, request) {
        roles.add(role);
        final rules = request['context']['design']['conventions'];
        expect(rules.single['value'], '8dp');
        if (role == 'builder')
          return {
            'edits': [edit(rows, rows.replaceAll('spacing:8', 'spacing:12'))],
          };
        return {'passed': true, 'findings': []};
      }, review: true);
      app.ok = true;
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        implement: true,
        repairs: 0,
      ).run(FeaturePlan({...plan().data, 'focus': 'lib/main.dart'}));
      expect(result['passed'], isTrue, reason: jsonEncode(result));
      expect(roles, {'builder', 'design', 'testing'});
      expect(source.readAsStringSync(), contains('spacing:12'));
    },
  );

  test('passes plan-based hints to both reviewers without failing a run', () async {
    source.writeAsStringSync(
      "import 'package:flutter/material.dart';\nWidget build() => const SizedBox();",
    );
    final spec = FeaturePlan({
      ...plan().data,
      'visual': {
        'designSpec': {
          'fontSizes': [16],
        },
        'viewports': ['tablet', 'phone', '360x780'],
      },
    });
    const draft =
        "Row(children:[SizedBox(width:190,child:Text('A',style:TextStyle(fontSize:15))),SizedBox(width:180)])";
    final reviewed = <String>{};
    final team = FakeTeam((role, request) {
      if (role == 'builder')
        return {
          'edits': [edit('const SizedBox()', draft)],
        };
      reviewed.add(role);
      expect(request['layoutHints'].first['fix'], contains('360dp'));
      expect(request['layoutHints'].last['code'], 'TextStyle.fontSize');
      return {'passed': true, 'findings': []};
    }, review: true);
    app.ok = true;
    final result = await FeatureWorkflow(
      store,
      app.request,
      team: team,
      apply: true,
      implement: true,
      repairs: 0,
    ).run(spec);
    expect(result['passed'], isTrue, reason: jsonEncode(result));
    expect(reviewed, {'design', 'testing'});
    expect(result['attempts'].single['layoutHints'], hasLength(2));
    expect(app.checks, 1);
  });

  group('recheck budget and reporting', () {
    final recipe = FeatureReopen({
      'type': 'Sheet',
      'close': 'DismissKey',
      'open': 'ShowKey',
    });
    late List<FeatureJson> messages;
    late bool supported, recovered, mismatched, changedTarget;
    setUp(() {
      source.writeAsStringSync(
        'class FormState extends State<Sheet> { void initState() { super.initState(); } }',
      );
      messages = [];
      supported = true;
      recovered = true;
      mismatched = false;
      changedTarget = false;
    });

    Future<FeatureJson> request(FeatureJson body) async {
      final reply = await app.request(body);
      if (body['action'] != 'feature') return reply;
      final result = reply['result'] as FeatureJson;
      if (body['prepare'] == true) {
        if (supported) result['reopenSupported'] = true;
        return reply;
      }
      if (app.checks > 1) {
        result['passed'] = true;
        return reply;
      }
      final prior = {
        ...result,
        'failure': 'original local failure',
        'errors': [],
        'cases': {
          'total': 1,
          'completed': 0,
          'passed': false,
          'cleanupFailures': [],
          'phases': [
            {'name': 'save', 'passed': false, 'failedStep': 2},
          ],
        },
        'visual': {'incomplete': false, 'passed': true, 'findings': []},
      };
      if (body['reopen'] == null) return {'ok': true, 'result': prior};
      return {
        'ok': true,
        'result': <String, dynamic>{
          ...result,
          'beforeReopen': prior,
          if (changedTarget) 'instance': 'elsewhere',
          'passed': recovered,
          'reopened': true,
          'recheck': {
            'case': 'save',
            'failedStep': mismatched ? 1 : 2,
            'widgetType': 'Sheet',
            'reopened': true,
            'status': recovered ? 'passed' : 'failed',
            'elapsedMs': 12,
          },
        },
      };
    }

    Future<FeatureJson> run({
      bool repeat = true,
      FeatureReopen? reopen,
      int repairs = 0,
    }) {
      final team = FakeTeam(
        (role, body) {
          messages.add({'role': role, ...body});
          if (role != 'builder') return {'passed': true, 'findings': []};
          return {
            'edits': [
              body['attempt'] == 1
                  ? edit('super.initState();', 'super.initState(); listen();')
                  : edit('listen();', 'listenAgain();'),
            ],
          };
        },
        review: true,
        stats: AgentStats(),
      );
      return FeatureWorkflow(
        store,
        request,
        team: team,
        apply: true,
        implement: true,
        repeatCases: repeat,
        reopen: reopen,
        repairs: repairs,
      ).run(plan(typing: true));
    }

    test('default offers advice and never sends transition keys', () async {
      final r = await run();
      expect(r['status'], 'failed');
      expect(r['attempts'].single['recheckAdvice'], contains('--reopen'));
      expect(app.log.any((b) => b.containsKey('reopen')), isFalse);
    });

    test('a different State type never triggers a transition', () async {
      final r = await run(
        reopen: FeatureReopen({...recipe.data, 'type': 'Other'}),
      );
      expect(r['status'], 'failed');
      expect(app.log.first['reopen']['type'], 'Other');
      expect(app.log.skip(1).any((b) => b.containsKey('reopen')), isFalse);
      expect(r.containsKey('recheck'), isFalse);
    });

    test(
      'requires explicit replay permission before contacting the worker',
      () async {
        await expectLater(
          run(reopen: recipe, repeat: false),
          throwsFormatException,
        );
        expect(app.log, isEmpty);
        expect(messages, isEmpty);
      },
    );

    test('an older worker stops before the first proposal', () async {
      supported = false;
      final r = await run(reopen: recipe);
      expect(r['status'], 'incomplete');
      expect(r['reason'], contains('Restart the writer'));
      expect(messages, isEmpty);
      expect(app.checks, 0);
    });

    test(
      'a recovery is retained locally and never counts as a first pass',
      () async {
        final r = await run(reopen: recipe);
        expect(r['passed'], isTrue, reason: jsonEncode(r));
        expect(r['agentStats']['firstPass'], isFalse);
        expect(r['recheck']['attempt'], 1);
        expect(r['attempts'].single['beforeReopen']['passed'], false);
        expect(
          messages.map((m) => m['role']),
          unorderedEquals(['builder', 'design', 'testing']),
        );
        for (final message in messages.skip(1)) {
          expect(message['evidence']['recheck']['status'], 'passed');
        }
        expect(jsonEncode(messages), isNot(contains('original local failure')));
      },
    );

    test(
      'a persistent failure can be repaired but only rechecked once per run',
      () async {
        recovered = false;
        final r = await run(reopen: recipe, repairs: 1);
        expect(r['passed'], isTrue, reason: jsonEncode(r));
        expect(r['attempts'], hasLength(2));
        expect(r['attempts'].last['reloadHints'].single['widgetType'], 'Sheet');
        expect(
          app.log.where((b) => b['reopen'] != null).map((b) => b['prepare']),
          [true, false],
        );
        final builder = messages.where((m) => m['role'] == 'builder').last;
        expect(builder['evidence']['evidence']['recheck']['status'], 'failed');
        for (final value in [
          'beforeReopen',
          'original local failure',
          'DismissKey',
          'ShowKey',
        ]) {
          expect(jsonEncode(messages), isNot(contains(value)));
        }
      },
    );

    for (final cause in ['changed device', 'wrong step']) {
      test('rejects a claimed recovery with $cause', () async {
        changedTarget = cause == 'changed device';
        mismatched = !changedTarget;
        final r = await run(reopen: recipe, repairs: 1);
        expect(r['status'], 'incomplete');
        expect(r['needsInspection'], true);
        expect(r['agentStats']['firstPass'], false);
        expect(app.checks, 1);
        expect(messages, hasLength(1));
      });
    }
  });

  group('literal builder edits', () {
    for (final eol in ['\n', '\r\n']) {
      test(
        'preserves ${jsonEncode(eol)}, BOM and original bytes across hunks',
        () {
          final other = eol == '\n' ? '\r\n' : '\n';
          final original = utf8.encode(
            '\uFEFF// Café${eol}  void first() {}${eol}  void second() {}$eol',
          );
          source.writeAsBytesSync(original);
          final edits = FeatureEdits(root);
          edits.apply([
            edit(
              '  void first() {}${other}  void second() {}',
              '  void third() {}${other}  void fourth() {}',
            ),
            edit('fourth() {}', 'fourth() {}${other}  void fifth() {}'),
          ], sourceRevision(root));
          expect(
            source.readAsBytesSync(),
            utf8.encode(
              '\uFEFF// Café${eol}  void third() {}${eol}  void fourth() {}${eol}  void fifth() {}$eol',
            ),
          );
          expect(edits.rollback(), isEmpty);
          expect(source.readAsBytesSync(), original);
        },
      );
    }

    test('mixed endings stay literal and failed hunks write nothing', () {
      source.writeAsStringSync('first\r\n  private\nlast');
      final edits = FeatureEdits(root);
      final rev = sourceRevision(root);
      expect(
        () => edits.apply([
          edit('first', 'changed'),
          edit('changed\n  private', 'secret'),
        ], rev),
        throwsA(
          isA<EditMismatch>().having(
            (e) => e.message,
            'reason',
            allOf(
              startsWith('Builder edit 2 did not match'),
              isNot(contains('private')),
              isNot(contains('secret')),
            ),
          ),
        ),
      );
      expect(sourceRevision(root), rev);
      expect(edits.files, isEmpty);
      edits.apply([edit('first\r\n  private', 'ok')], rev);
      expect(source.readAsStringSync(), 'ok\nlast');
    });

    test(
      'still rejects indentation drift, duplicates, overlaps and normalized no-ops',
      () {
        source.writeAsStringSync('  a\r\n  a\r\nbbb\r\n');
        final rev = sourceRevision(root);
        for (final hunk in [
          edit('a\n a', 'x'),
          edit('  a\n', 'x'),
          edit('bb', 'x'),
          edit('bbb\n', 'bbb\r\n'),
        ]) {
          expect(
            () => FeatureEdits(root).apply([hunk], rev),
            throwsA(isA<EditMismatch>()),
          );
          expect(sourceRevision(root), rev);
        }
      },
    );
  });

  group('metered workflow', () {
    late FeatureTeam team;
    setUp(() {
      final script = File(p.join(root.path, 'adapter.dart'))
        ..writeAsStringSync(r'''
import 'dart:io';
import 'dart:convert';
Future<void> main() async {
  final body = jsonDecode(await stdin.transform(utf8.decoder).join());
  final attempt = body['attempt'];
  final role = body['role'];
  stdout.write(jsonEncode({
    if (role == 'builder') 'edits': [
      {'path':'lib/main.dart', 'before':attempt == 1 ? '{}' : '{1;}', 'after':'{$attempt;}'}
    ] else ...{'passed':true,'findings':[]},
    if (body['reportUsage'] == true && role != 'testing')
      'usage': {'inputTokens':20,'cachedInputTokens':15,'outputTokens':5,'private':'hidden text'},
  }));
}
''');
      team = FeatureTeam({
        for (final role in ['builder', 'design', 'testing'])
          role: [Platform.resolvedExecutable, script.path],
      }, stats: AgentStats());
    });

    test(
      'captures parallel reviewers without inventing a full total',
      () async {
        app.ok = true;
        final result = await FeatureWorkflow(
          store,
          app.request,
          team: team,
          apply: true,
          implement: true,
        ).run(plan());
        expect(result['passed'], isTrue, reason: jsonEncode(result));
        final stats = result['agentStats'];
        expect(stats['firstPass'], isTrue);
        expect(stats['calls'], 3);
        expect(stats['reportedCalls'], 2);
        expect(stats['totalTokens'], isNull);
        expect(stats['inputTokens'], 40);
        expect(stats['outputTokens'], 10);
        expect(stats['cachedInputTokens'], 30);
        expect((stats['byCall'] as List).map((c) => c['role']), [
          'builder',
          'design',
          'testing',
        ]);
        expect(jsonEncode(result), isNot(contains('hidden text')));
        expect(jsonEncode(result['attempts']), isNot(contains('inputTokens')));
      },
    );

    test('a successful repair does not become a first pass', () async {
      team.commands.removeWhere((r, _) => r != 'builder');
      final result = await FeatureWorkflow(
        store,
        (body) {
          app.ok = app.checks > 0;
          return app.request(body);
        },
        team: team,
        apply: true,
        implement: true,
      ).run(plan());
      expect(result['passed'], isTrue, reason: jsonEncode(result));
      final stats = result['agentStats'];
      expect(stats['firstPass'], isFalse);
      expect(stats['repairCalls'], 1);
      expect(stats['totalTokens'], 50);
      expect(stats['byCall'].last['attempt'], 2);
      expect(stats['byCall'].last['elapsedMs'], isNonNegative);
      expect(stats['byCall'].last['answered'], isTrue);
    });

    test('incomplete evidence never counts as a verdict', () async {
      app.incomplete = true;
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        implement: true,
      ).run(plan());
      expect(result['status'], 'incomplete');
      expect(result['agentStats']['totalTokens'], 25);
      expect(result['agentStats'].containsKey('firstPass'), isFalse);
      expect(source.readAsStringSync(), 'void main() {}');
    });

    test(
      'an unmatched edit reports its index without source or firstPass',
      () async {
        source.writeAsStringSync('private content');
        final result = await FeatureWorkflow(
          store,
          app.request,
          team: team,
          apply: true,
          implement: true,
        ).run(plan());
        expect(result['status'], 'incomplete');
        expect(result['reason'], startsWith('Builder edit 1 did not match'));
        expect(result['agentStats'].containsKey('firstPass'), isFalse);
        expect(result['reason'], isNot(contains('private content')));
      },
    );

    test('opt out keeps the existing request and result', () async {
      final plain = FeatureTeam({'builder': team.commands['builder']!});
      app.ok = true;
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: plain,
        apply: true,
        implement: true,
      ).run(plan());
      expect(result['passed'], isTrue);
      expect(result.containsKey('agentStats'), isFalse);
    });

    test(
      'invalid counts, missing replies, and comparison candidates stay distinct',
      () async {
        final stats = team.stats!;
        for (final bad in [-1, 1.5, true, 1000000001, null, '0']) {
          await stats.measure('builder', {'phase': 'repair', 'candidate': 1}, (
            call,
          ) async {
            AgentStats.readUsage(call, {'inputTokens': bad, 'outputTokens': 2});
            return {};
          });
        }
        await expectLater(
          stats.measure(
            'testing',
            {},
            (_) async => throw StateError('private content'),
          ),
          throwsStateError,
        );
        expect(stats.summary, {
          'calls': 7,
          'repairCalls': 0,
          'candidateCalls': 6,
          'reportedCalls': 0,
        });
        expect(stats.report['byCall'].last['answered'], isFalse);
        expect(jsonEncode(stats.report), isNot(contains('private content')));
        await stats.measure('planner', {}, (call) async {
          AgentStats.readUsage(call, {
            'inputTokens': 0,
            'outputTokens': 0,
            'cachedInputTokens': 2,
          });
          return {};
        });
        expect(stats.summary['reportedCalls'], 1);
        expect(stats.summary.containsKey('cachedInputTokens'), isFalse);
        expect(stats.summary.containsKey('totalTokens'), isFalse);
      },
    );
  });

  group('guarded proposals', () {
    const original = 'void main() {}';
    final broken = edit(
      original,
      "import 'package:flutter/material.dart'; Widget build()=>AlertDialog(content:LayoutBuilder(builder:privateBuilder));",
    );
    test('does not touch disk or the app for a rejected proposal', () async {
      final team = FakeTeam((role, _) {
        expect(role, 'builder');
        return {
          'edits': [broken],
        };
      }, review: true);
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        implement: true,
        repairs: 0,
      ).run(plan(typing: true));
      expect(result['status'], 'failed');
      expect(result['reason'], contains('before writing'));
      expect(result['rejectedProposals'], 1);
      expect(
        result['attempts'].single['rejected'].single['code'],
        'AlertDialog.LayoutBuilder',
      );
      expect(jsonEncode(result), isNot(contains('privateBuilder')));
      expect(result['files'], isEmpty);
      expect(result.containsKey('needsInspection'), isFalse);
      expect(app.log.single['prepare'], isTrue);
      expect(source.readAsStringSync(), original);
    });

    test(
      'a rejected first draft uses budget without consuming the action replay',
      () async {
        app.ok = true;
        var builders = 0;
        final team = FakeTeam((role, request) {
          expect(role, 'builder');
          expect(source.readAsStringSync(), original);
          if (++builders == 1)
            return {
              'edits': [broken],
            };
          expect(request.containsKey('evidence'), isFalse);
          expect(
            request['rejectedProposal']['issues'].single['kind'],
            'intrinsicSize',
          );
          expect(jsonEncode(request), isNot(contains('privateBuilder')));
          return {
            'edits': [edit('{}', '{ runApp(app); }')],
          };
        });
        final result = await FeatureWorkflow(
          store,
          app.request,
          team: team,
          apply: true,
          implement: true,
          repairs: 1,
        ).run(plan(typing: true));
        expect(result['passed'], isTrue, reason: jsonEncode(result));
        expect(result['attempts'].last['reloadHints'].single['hook'], 'main');
        expect(result['rejectedProposals'], 1);
        expect(app.checks, 1);
        expect(builders, 2);
      },
    );

    test(
      'the same rejection stops even when more calls are available',
      () async {
        final team = FakeTeam(
          (_, _) => {
            'edits': [broken],
          },
        );
        final result = await FeatureWorkflow(
          store,
          app.request,
          team: team,
          apply: true,
          implement: true,
          repairs: 3,
        ).run(plan());
        expect(result['status'], 'failed');
        expect(result['rejectedProposals'], 2);
        expect(app.log, hasLength(1));
      },
    );

    test(
      'repairs retain measured evidence and roll back earlier writes once',
      () async {
        var calls = 0;
        final team = FakeTeam((role, request) {
          calls++;
          if (calls == 1)
            return {
              'edits': [edit('{}', '{ doSomething(); }')],
            };
          expect(request['evidence']['number'], 1);
          expect(request['evidence']['reloadHints'].single['hook'], 'main');
          expect(source.readAsStringSync(), contains('doSomething'));
          if (calls == 3)
            expect(
              request['rejectedProposal']['issues'].first['kind'],
              'syntax',
            );
          return {
            'edits': [edit('doSomething();', 'oops(')],
          };
        });
        final result = await FeatureWorkflow(
          store,
          app.request,
          team: team,
          apply: true,
          implement: true,
          repairs: 2,
        ).run(plan());
        expect(calls, 3);
        expect(result['status'], 'failed');
        expect(result['rollback']['restored'], isTrue);
        expect(source.readAsStringSync(), original);
        expect(app.checks, 1);
        expect(app.log.where((row) => row['action'] == 'call'), hasLength(1));
      },
    );
  });

  group('independent repair comparison', () {
    final spec = FeaturePlan({
      ...plan().data,
      'visual': {'checkpoints': true},
    });
    const original = 'void main() {}';
    late List<String> seen;
    late List<int> proposals;
    setUp(() {
      seen = [];
      proposals = [];
    });

    Future<FeatureJson> compare({
      List<Map<String, int>> issues = const [{}, {}, {}],
      List<String?>? overlap,
      List<int> largeCounts = const [0, 1, 1, 1],
      int? reject,
      Set<int> broken = const {},
      int? incomplete,
      int? drift,
      int? missing,
      int? conflict,
      bool failRestore = false,
      bool clean = false,
      FeaturePlan? target,
      int budget = 2,
      bool implement = false,
    }) {
      final team = FakeTeam((role, request) {
        expect(role, 'builder');
        expect(source.readAsStringSync(), original);
        expect(request['evidence']['number'], 1);
        expect(jsonEncode(request), isNot(contains('sharedStyles')));
        final id = request['candidate'] as int;
        expect(request['priorCandidates'], hasLength(id - 1));
        proposals.add(id);
        if (broken.contains(id))
          return {
            'edits': [edit(original, 'void main( {')],
          };
        return {
          'edits': [edit(original, 'void main() { /* repair $id */ }')],
        };
      });
      Future<FeatureJson> request(FeatureJson body) async {
        final response = await app.request(body);
        if (body['prepare'] == true) return response;
        if (body['action'] == 'call') {
          expect(body['tool'], 'hot_reload');
          expect(source.readAsStringSync(), original);
          return {'ok': !failRestore};
        }
        final index = seen.length;
        seen.add(source.readAsStringSync());
        if (index == conflict) source.writeAsStringSync('external');
        final ok = (index != 0 || clean) && index != reject;
        final data = response['result'];
        data['passed'] = ok;
        data['incomplete'] = index == incomplete;
        data['cases'] = {'passed': true};
        data['visual'] = {
          'incomplete': false,
          'passed': ok,
          'checkpoints': [
            {
              'phase': 'save',
              'incomplete': false,
              'passed': ok,
              'states': [
                {
                  'name': 'current',
                  'incomplete': false,
                  'restored': true,
                  if (index != missing)
                    'issues': index == 0
                        ? {'overflows': 1, 'offGridSpacing': 2}
                        : issues[index - 1],
                  'measurements': [
                    {
                      'name': 'current',
                      'viewport': '390x810',
                      'scale': 1,
                      'inset': 0,
                      'deviceInset': index == drift ? 201 : 0,
                      'anchorVisible': true,
                    },
                  ],
                },
                if (overlap != null)
                  {
                    'name': 'largeText',
                    'incomplete': false,
                    'restored': true,
                    'issues': {'offGridSpacing': largeCounts[index]},
                    'sharedStyles': {'offGridSpacing': overlap[index]},
                    'measurements': [
                      {
                        'name': 'largeText',
                        'viewport': '390x810',
                        'scale': 2,
                        'inset': 0,
                        'deviceInset': 0,
                        'anchorVisible': true,
                      },
                    ],
                  },
              ],
            },
          ],
        };
        return response;
      }

      return FeatureWorkflow(
        store,
        request,
        team: team,
        apply: true,
        repairs: budget,
        compareRepairs: true,
        implement: implement,
      ).run(target ?? spec);
    }

    final scaled = FeaturePlan({
      ...plan().data,
      'visual': {
        'checkpoints': true,
        'states': ['largeText'],
      },
    });
    const sites = 'abcdefghijklmnop';
    const sameCurrent = [
      {'offGridSpacing': 2},
      {'offGridSpacing': 2},
      {'offGridSpacing': 2},
    ];
    for (final missing in [null, 'different', '0123456789ABCDEF']) {
      test(
        'only reobserved advisories qualify when proof is $missing',
        () async {
          final result = await compare(
            target: scaled,
            issues: sameCurrent,
            overlap: [sites, missing, sites, sites],
          );
          expect(result['passed'], true, reason: jsonEncode(result));
          final comparison = result['comparison'];
          expect(comparison['selected'], 2);
          expect(comparison['candidates'].first['eligible'], false);
          expect(comparison['confirmation']['issues'], 3);
          expect(comparison['confirmation']['alreadyVisibleAtCurrentScale'], {
            'offGridSpacing': 1,
          });
        },
      );
    }
    for (final changedCount in [true, false]) {
      test(
        'confirmation rejects new exposure or changed proof (count $changedCount)',
        () async {
          final result = await compare(
            target: scaled,
            issues: sameCurrent,
            overlap: [sites, sites, sites, changedCount ? sites : null],
            largeCounts: [0, 1, 1, changedCount ? 2 : 1],
          );
          expect(result['passed'], false);
          expect(result['comparison']['confirmation']['eligible'], false);
          expect(source.readAsStringSync(), original);
        },
      );
    }

    test(
      'skip unsafe candidates and still confirm the best safe one',
      () async {
        final result = await compare(broken: {2});
        expect(result['status'], 'passed', reason: jsonEncode(result));
        expect(result['comparison']['selected'], 1);
        expect(result['comparison']['candidates'].last['eligible'], isFalse);
        expect(result['comparison']['candidates'].last['blocking'], ['syntax']);
        expect(seen, [original, contains('repair 1'), contains('repair 1')]);
      },
    );

    test('compare never reloads when all candidates are unsafe', () async {
      final result = await compare(broken: {1, 2});
      expect(result['status'], 'failed');
      expect(proposals, [1, 2]);
      expect(seen, [original]);
      expect(source.readAsStringSync(), original);
      expect(app.log.where((row) => row['action'] == 'call'), isEmpty);
    });

    test(
      'runs against original sources, selects fewer issues and rechecks the exact winning patch',
      () async {
        final result = await compare(
          issues: [
            {'offGridSpacing': 1},
            {},
            {},
          ],
        );
        expect(result['passed'], true, reason: jsonEncode(result));
        expect(proposals, [1, 2]);
        expect(seen, [
          original,
          contains('repair 1'),
          contains('repair 2'),
          contains('repair 2'),
        ]);
        expect(source.readAsStringSync(), seen.last);
        expect(result['comparison']['selected'], 2);
        expect(result['comparison']['baselineIssues'], 3);
        expect(result['comparison']['confirmation']['eligible'], true);
        expect(
          jsonEncode(store.readRun(result['run'])),
          isNot(contains('void main')),
        );
      },
    );
    test(
      'tie goes to the first candidate, a new finding cannot offset fewer others',
      () async {
        final result = await compare(
          issues: [
            {'offGridSpacing': 2},
            {'narrowText': 1},
            {'offGridSpacing': 2},
            {'offGridSpacing': 2},
          ],
          budget: 3,
        );
        expect(result['passed'], true);
        expect(result['comparison']['selected'], 1);
        expect(
          result['comparison']['candidates'][1]['reason'],
          contains('narrowText'),
        );
        expect(source.readAsStringSync(), contains('repair 1'));
      },
    );
    test('failed checks exclude a cleaner-looking candidate', () async {
      final result = await compare(
        reject: 1,
        issues: [
          {},
          {'offGridSpacing': 1},
          {'offGridSpacing': 1},
        ],
      );
      expect(result['status'], 'passed');
      expect(result['comparison']['selected'], 2);
      expect(result['comparison']['candidates'][0]['eligible'], false);
      expect(source.readAsStringSync(), contains('repair 2'));
    });
    test('unmatched measurements and missing counts cannot win', () async {
      final result = await compare(drift: 1, missing: 2);
      expect(result['status'], 'failed');
      expect(result['comparison']['selected'], isNull);
      expect(result['rollback']['reloaded'], true);
      expect(source.readAsStringSync(), original);
      expect(seen, hasLength(3));
    });
    test(
      'a regression on confirmation rolls back even if all ordinary checks pass',
      () async {
        final result = await compare(
          issues: [
            {},
            {},
            {'offGridSpacing': 1},
          ],
        );
        expect(result['status'], 'failed');
        expect(result['comparison']['selected'], isNull);
        expect(
          result['comparison']['confirmation']['reason'],
          contains('offGridSpacing'),
        );
        expect(source.readAsStringSync(), original);
      },
    );
    test('no edits or builder calls on a passing baseline', () async {
      expect((await compare(clean: true))['status'], 'passed');
      expect(proposals, isEmpty);
      expect(seen, [original]);
    });
    test(
      'requires all checkpoints, two proposals and read-only cases before connecting',
      () async {
        await expectLater(compare(target: plan()), throwsFormatException);
        await expectLater(
          compare(
            target: FeaturePlan({
              ...plan(typing: true).data,
              'visual': {'checkpoints': true},
            }),
          ),
          throwsFormatException,
        );
        await expectLater(compare(budget: 1), throwsFormatException);
        await expectLater(compare(implement: true), throwsFormatException);
        expect(app.log, isEmpty);
      },
    );
    test(
      'stops on an incomplete sample and does not reload over a lost session',
      () async {
        final result = await compare(incomplete: 1);
        expect(result['status'], 'incomplete');
        expect(proposals, [1]);
        expect(result['needsInspection'], true);
        expect(source.readAsStringSync(), original);
        expect(app.log.where((e) => e['action'] == 'call'), isEmpty);
      },
    );
    test(
      'a failed restore stops comparison before any further proposal',
      () async {
        final result = await compare(failRestore: true);
        expect(result['status'], 'incomplete');
        expect(result['needsInspection'], true);
        expect(proposals, [1]);
        expect(source.readAsStringSync(), original);
        expect(result['rollback']['reloaded'], false);
      },
    );
    test('an external source write is never rolled back', () async {
      final result = await compare(conflict: 1);
      expect(result['status'], 'incomplete');
      expect(result['needsInspection'], true);
      expect(source.readAsStringSync(), 'external');
      expect(proposals, [1]);
      expect(result['rollback']['conflicts'], ['lib/main.dart']);
    });
  });

  test(
    'only requested design guidance reaches the builder before the first edit',
    () async {
      app.ok = true;
      final team = FakeTeam((role, request) {
        expect(role, 'builder');
        expect(request['phase'], 'implement');
        expect(request['designPatterns'].keys, ['primaryAction']);
        expect(request['designPatterns']['primaryAction'], contains('48×48'));
        return {
          'edits': [edit('main', 'changed')],
        };
      });
      final result =
          await FeatureWorkflow(
            store,
            app.request,
            team: team,
            apply: true,
            implement: true,
          ).run(
            FeaturePlan({
              ...plan().data,
              'visual': {
                'learn': 'off',
                'designSpec': {
                  'composition': [
                    for (final key in ['save', 'reset'])
                      {
                        'check': 'primaryAction',
                        'keys': [key],
                      },
                  ],
                },
              },
            }),
          );
      expect(result['passed'], true, reason: '${result["reason"]}');
      expect(result['designPatterns'].length, 1);
    },
  );

  test(
    'repair history follows evidence and reviewer approval, stays opt-in',
    () async {
      final memory = RepairMemory(Directory(p.join(root.path, 'private')));
      final spec = FeaturePlan({
        ...plan().data,
        'visual': {
          'states': ['keyboardOpen'],
          'designSpec': {
            'composition': [
              {
                'check': 'primaryAction',
                'keys': ['save'],
              },
            ],
          },
        },
      });
      Future<FeatureJson> request(FeatureJson body) async {
        final reply = await app.request(body);
        if (body['action'] == 'feature' && body['prepare'] == false) {
          reply['result']['visual'] = <String, dynamic>{
            'passed': app.ok,
            'states': [
              {
                'name': 'keyboardOpen',
                'measurements': [
                  {'deviceInset': 249},
                ],
              },
            ],
            'findings': [
              if (!app.ok)
                {
                  'kind': 'primaryAction',
                  'target': 'save',
                  'state': 'keyboardOpen',
                  'severity': 'error',
                  'location': 'lib/main.dart:1:1',
                },
            ],
          };
        }
        return reply;
      }

      for (final approved in [false, true]) {
        app.ok = false;
        final team = FakeTeam((role, message) {
          if (role == 'builder') {
            app.ok = true;
            return {
              'edits': [
                edit('{}', '{ print(MediaQuery.viewInsetsOf(context)); }'),
              ],
            };
          }
          return {
            'passed': approved,
            'findings': approved ? [] : ['Review required'],
          };
        }, review: true);
        final result = await FeatureWorkflow(
          store,
          request,
          team: team,
          apply: true,
          repairs: 1,
          repairMemory: memory,
        ).run(spec);
        expect(result['passed'], approved, reason: jsonEncode(result));
        expect(memory.recall(spec.visual), hasLength(approved ? 1 : 0));
      }
      final local = await FeatureWorkflow(store, request).run(spec);
      expect(local.containsKey('repairHistory'), isFalse);
      final shared = await FeatureWorkflow(
        store,
        request,
        repairMemory: RepairMemory(memory.home),
      ).run(spec);
      expect(shared['repairHistory'].single['verified'], 1);
    },
  );

  test('enforcement stops before edits on unavailable baseline', () async {
    final runner = FeatureWorkflow(
      store,
      app.request,
      team: FakeTeam((_, _) => fail('No edit without measurements')),
      apply: true,
      implement: true,
    );
    final result = await runner.run(
      FeaturePlan({
        ...plan().data,
        'visual': {'learn': 'enforce'},
      }),
    );
    expect(result['status'], 'incomplete');
    expect(result['reason'], contains('style samples'));
    expect(app.log.single['learn'], isTrue);
    expect(source.readAsStringSync(), 'void main() {}');
  });

  test(
    'implementation uses the same learned pattern across a repair',
    () async {
      app.ok = true;
      var attempt = 0;
      List<FeatureJson> samples(String value) => [
        {
          'viewport': '390x810',
          'truncated': false,
          'rows': [
            {
              'role': 'List/Item/Text (dark ltr 16.00)',
              'property': 'type',
              'value': value,
              'count': 5,
              'source': 'lib/main.dart:1:1',
            },
          ],
        },
      ];
      Future<FeatureJson> worker(FeatureJson message) async {
        expect(message['learn'], true);
        final response = await app.request(message);
        final result = response['result'];
        if (message['prepare'] == true) {
          result['samples'] = samples('15sp/500');
        } else {
          result['visual'] = <String, dynamic>{
            'passed': true,
            'findings': [],
            'samples': samples(++attempt == 1 ? '20sp/400' : '15sp/500'),
          };
        }
        return response;
      }

      final team = FakeTeam((role, request) {
        expect(
          request['designBaseline']['patterns'].single['value'],
          '15sp/500',
        );
        if (request['phase'] == 'repair') {
          final review = request['evidence']['evidence']['visual'];
          expect(review['findings'].single['actual'], '20sp/400');
          expect(review.containsKey('samples'), false);
          return {
            'edits': [edit('changed', 'fixed')],
          };
        }
        return {
          'edits': [edit('main', 'changed')],
        };
      });
      final result =
          await FeatureWorkflow(
            store,
            worker,
            team: team,
            apply: true,
            implement: true,
          ).run(
            FeaturePlan({
              ...plan().data,
              'visual': {'learn': 'enforce'},
            }),
          );
      expect(result['status'], 'passed', reason: jsonEncode(result));
      expect(attempt, 2);
      expect(app.log.where((m) => m['prepare'] == true), hasLength(1));
      expect(source.readAsStringSync(), 'void fixed() {}');
    },
  );

  group('measured style correction', () {
    const original =
        "\uFEFFimport 'package:flutter/material.dart';\r\nWidget view() =>\r\n  Text('private label', style: TextStyle(fontSize:18));\r\nconst title='old';\r\n";
    const site = 'lib/main.dart:3:3';
    late int builderCalls, reviewCalls, measurements;
    late String scenario;
    late FakeTeam team;
    setUp(() {
      builderCalls = reviewCalls = measurements = 0;
      scenario = 'standard';
      source.writeAsBytesSync(utf8.encode(original));
      app.ok = true;
      team = FakeTeam((role, request) {
        if (role != 'builder') {
          reviewCalls++;
          return {
            'passed': !(scenario == 'review' && measurements == 1),
            'findings': [],
          };
        }
        builderCalls++;
        if (builderCalls == 1)
          return {
            'edits': [
              edit("'old'", "'new'"),
              edit(
                'fontSize:18',
                scenario == 'expression' ? 'fontSize:6+6' : 'fontSize:12',
              ),
            ],
          };
        return {
          'edits': [
            edit(
              scenario == 'expression' ? 'fontSize:6+6' : 'fontSize:12',
              'fontSize:18',
            ),
          ],
        };
      }, review: true);
    });
    List<FeatureJson> sample(String value, {int count = 4, String at = site}) =>
        [
          {
            'viewport': '390x844',
            'truncated': false,
            'rows': [
              {
                'role': 'Item/Row/Text (light ltr 16.00)',
                'property': 'type',
                'value': value,
                'count': count,
                'source': at,
              },
            ],
          },
        ];
    Future<FeatureJson> worker(FeatureJson message) async {
      final reply = await app.request(message);
      if (message['action'] == 'call') return reply;
      final result = reply['result'];
      if (message['prepare'] == true) {
        result['samples'] = sample('18sp/400');
        return reply;
      }
      measurements++;
      final first = measurements == 1;
      final failed =
          (scenario == 'assertion' && first) ||
          (scenario == 'regression' && !first);
      result['passed'] = !failed;
      result['cases'] = {
        'passed': !failed,
        'completed': failed ? 0 : 1,
        'total': 1,
      };
      result['errors'] = [];
      result['visual'] = <String, dynamic>{
        'passed': true,
        'incomplete': false,
        'findings': [],
        'samples': sample(
          first ? '12sp/400' : '18sp/400',
          at: first && scenario == 'moved' ? 'lib/main.dart:3:4' : site,
          count:
              (first && scenario == 'partial' || !first && scenario == 'lost')
              ? 3
              : 4,
        ),
      };
      return reply;
    }

    FeatureWorkflow runner({bool enabled = true, int budget = 1}) =>
        FeatureWorkflow(
          store,
          worker,
          apply: true,
          implement: true,
          fixStyle: enabled,
          team: team,
          repairs: budget,
        );
    FeaturePlan spec({bool typing = false, String mode = 'enforce'}) =>
        FeaturePlan({
          ...plan(typing: typing).data,
          'visual': {'learn': mode},
        });

    test(
      'rechecks all gates without another builder and preserves BOM and CRLF',
      () async {
        final r = await runner().run(spec());
        expect(r['passed'], isTrue, reason: jsonEncode(r));
        expect(builderCalls, 1);
        expect(measurements, 2);
        expect(reviewCalls, 4);
        expect(r['attempts'].first['passed'], isFalse);
        expect(r['styleCorrection'], {
          'attempt': 2,
          'property': 'type',
          'location': site,
          'affected': 4,
          'actual': '12sp/400',
          'expected': '18sp/400',
          'remeasured': true,
        });
        expect(jsonEncode(r), isNot(contains('private label')));
        expect(
          source.readAsBytesSync(),
          utf8.encode(original.replaceFirst("'old'", "'new'")),
        );
      },
    );

    test('missing required style coverage stops before the builder', () async {
      final result = await FeatureWorkflow(
        store,
        worker,
        team: team,
        apply: true,
        implement: true,
        fixStyle: true,
        requireStyle: {'padding', 'type'},
      ).run(spec());
      expect(result['status'], 'incomplete');
      expect(result['styleCoverage'], {
        'properties': ['type'],
        'missing': ['padding'],
      });
      expect(builderCalls, 0);
      expect(app.checks, 0);
      expect(source.readAsBytesSync(), utf8.encode(original));
    });

    for (final mode in [
      'disabled',
      'expression',
      'partial',
      'moved',
      'review',
      'assertion',
    ]) {
      test('delegates $mode to the normal repair builder', () async {
        scenario = mode;
        final r = await runner(enabled: mode != 'disabled').run(spec());
        expect(r['passed'], isTrue, reason: jsonEncode(r));
        expect(builderCalls, 2);
        expect(r, isNot(contains('styleCorrection')));
      });
    }
    for (final mode in ['lost', 'regression']) {
      test('rolls both edits back on $mode after correction', () async {
        scenario = mode;
        final r = await runner().run(spec());
        expect(r['passed'], isFalse);
        expect(builderCalls, 1);
        expect(r['styleCorrection']['remeasured'], mode == 'regression');
        expect(r['rollback']['restored'], isTrue);
        expect(source.readAsBytesSync(), utf8.encode(original));
      });
    }
    test(
      'refuses replayable actions, missing enforcement and zero repair budget before connecting',
      () async {
        await expectLater(
          runner().run(spec(typing: true)),
          throwsFormatException,
        );
        await expectLater(
          runner().run(spec(mode: 'suggest')),
          throwsFormatException,
        );
        await expectLater(runner(budget: 0).run(spec()), throwsFormatException);
        expect(app.log, isEmpty);
        expect(builderCalls, 0);
      },
    );
  });

  test('rejects an invalid plan before modifying any files', () {
    for (final bad in [
      {...plan().data, 'shell': 'hello'},
      {...plan().data, 'cases': []},
      {
        ...plan().data,
        'visual': {'unknown': 1},
      },
      {
        ...plan().data,
        'performance': {'minFrames': 10},
      },
      {
        ...plan().data,
        'cases': [
          {
            'name': 'x',
            'steps': [
              {'tool': 'assert_widget', 'arguments': <String, dynamic>{}},
            ],
          },
        ],
      },
    ]) {
      expect(() => FeaturePlan(bad), throwsFormatException);
    }
  });

  test(
    'source notes expire on edit, explicit notes replace by ID, history is bounded',
    () async {
      await store.exclusive(() async {
        store.note(
          'space',
          text: 'Use the shared gutter.',
          scope: 'lib/main.dart',
        );
        expect(store.memory()['notes'].single['stale'], false);
        source.writeAsStringSync('updated');
        expect(store.memory()['notes'].single['stale'], true);
        store.note('space', text: 'Check older devices', kind: 'pitfall');
        expect(store.memory()['notes'], hasLength(1));
        expect(
          () => store.note('secret', text: 'password=hidden'),
          throwsFormatException,
        );
        expect(
          () => store.note('escape', text: 'x', scope: '../note'),
          throwsFormatException,
        );
        store.note('space');
        expect(store.memory()['notes'], isEmpty);
        for (var i = 0; i < 25; i++) {
          store.record({'number': i});
        }
        expect(store.memory()['history'], hasLength(20));
        expect(store.memory()['history'].first['number'], 24);
      });
    },
  );

  test(
    'interrupted run requires explicit acknowledgement, never replays',
    () async {
      await store.exclusive(() async {
        store.begin('run-prior');
        store.checkpoint('run-prior', {'stage': 'verify'});
      });
      final runner = FeatureWorkflow(store, app.request);
      await expectLater(runner.run(plan()), throwsStateError);
      expect(app.log, isEmpty);
      expect(() => store.acknowledge('run-unrelated'), throwsStateError);
      expect(store.readRun('run-prior')['stage'], 'verify');
      store.acknowledge('run-prior');
      app.ok = true;
      expect((await runner.run(plan()))['passed'], true);
      expect(store.pending, isNull);
    },
  );

  test(
    'preflight all anchors, paths and revisions, no clobber on rollback',
    () {
      final editor = FeatureEdits(root);
      final base = sourceRevision(root);
      for (final bad in [
        'lib/../outside.dart',
        'lib/../lib/main.dart',
        'lib/x.g.dart',
        'test/widget_test.dart',
        'lib\\\\main.dart',
        '/lib/main.dart',
        'lib/main.dart:other',
      ]) {
        expect(
          () => editor.apply([
            edit('main', 'changed'),
            {...edit('bad', 'new'), 'path': bad},
          ], base),
          throwsFormatException,
        );
        expect(source.readAsStringSync(), 'void main() {}');
      }
      expect(
        () => editor.apply([edit('main', 'new'), edit('missing', 'new')], base),
        throwsFormatException,
      );
      expect(source.readAsStringSync(), 'void main() {}');
      editor.apply([
        edit('main', 'first'),
        {'path': 'lib/new.dart', 'before': null, 'after': 'class Page {}'},
      ], base);
      expect(
        () => editor.apply([edit('first', 'second')], base),
        throwsStateError,
      );
      source.writeAsStringSync('user edit');
      expect(editor.rollback(), ['lib/main.dart']);
      expect(source.readAsStringSync(), 'user edit');
      expect(File(p.join(root.path, 'lib', 'new.dart')).existsSync(), false);
    },
  );

  test(
    'one implementation and one repair share facts but reviews stay independent',
    () async {
      final seen = <String>[];
      final team = FakeTeam((role, request) {
        seen.add(role);
        if (role == 'builder') {
          final repairing = request['phase'] == 'repair';
          if (repairing)
            expect(request['evidence']['reviews']['design']['passed'], false);
          app.ok = true;
          return {
            'edits': [repairing ? edit('one', 'two') : edit('main', 'one')],
          };
        }
        expect(request['evidence']['reviews'], isNull);
        final accept = role == 'testing' || request['attempt'] == 2;
        return {
          'passed': accept,
          'findings': accept ? [] : ['layout'],
        };
      }, review: true);
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        implement: true,
      ).run(plan());
      expect(result['status'], 'passed');
      expect(source.readAsStringSync(), 'void two() {}');
      expect(seen, [
        'builder',
        'design',
        'testing',
        'builder',
        'design',
        'testing',
      ]);
      expect(app.checks, 2);
      expect(store.readRun(result['run'])['passed'], true);
      expect(store.pending, isNull);
      expect(jsonEncode(store.memory()), isNot(contains('layout')));
    },
  );

  test(
    'an unchanged diagnostic stops the loop and rolls back the builder',
    () async {
      final team = FakeTeam(
        (role, input) => {
          'edits': [edit('main', 'replaced')],
        },
      );
      final result = await FeatureWorkflow(
        store,
        app.request,
        team: team,
        apply: true,
        repairs: 3,
      ).run(plan());
      expect(app.checks, 2);
      expect(result['status'], 'failed');
      expect(result['reason'], contains('same failure'));
      expect(result['rollback']['reloaded'], isTrue);
      expect(source.readAsStringSync(), 'void main() {}');
    },
  );

  test('a mutating case is not replayed without an explicit option', () async {
    final team = FakeTeam((_, _) => fail('builder should not run'));
    final result = await FeatureWorkflow(
      store,
      app.request,
      team: team,
      apply: true,
      repairs: 3,
    ).run(plan(typing: true));
    expect(result['status'], 'failed');
    expect(result['reason'], contains('repeat-cases'));
    expect(app.checks, 1);
  });

  for (final problem in ['changed', 'disconnect', 'incomplete']) {
    test(
      '$problem evidence cannot trigger a repair or a stale reload',
      () async {
        app
          ..ok = true
          ..changed = problem == 'changed'
          ..disconnect = problem == 'disconnect'
          ..incomplete = problem == 'incomplete';
        final team = FakeTeam(
          (_, _) => {
            'edits': [edit('main', 'trial')],
          },
        );
        final result = await FeatureWorkflow(
          store,
          app.request,
          team: team,
          apply: true,
          implement: true,
          repeatCases: true,
        ).run(plan(typing: true));
        expect(result['status'], 'incomplete');
        expect(app.checks, 1);
        expect(app.log.last['action'], 'feature');
        expect(source.readAsStringSync(), 'void main() {}');
        expect(store.pending, result['run']);
        expect(result['needsInspection'], true);
      },
    );
  }

  test('test failure hints identify the source without echoing app data', () {
    final facts = qualityDiagnostics(
      'pumpAndSettle timed out\nuser=private\n'
      '#2 test.<fn> (file:///C:/Users/private/app/test/history_test.dart:124:9)\n'
      r'error - lib\ui\card.dart:43:2 - sensitive text',
    );
    expect(facts, {
      'locations': ['test/history_test.dart:124:9', 'lib/ui/card.dart:43:2'],
      'diagnostics': ['pumpAndSettle timed out'],
    });
  });

  test('an unresponsive reviewer cannot stall verification', () async {
    final script = File(p.join(root.path, 'stalled.dart'))
      ..writeAsStringSync(
        'Future<void> main() => Future<void>.delayed(const Duration(minutes: 2));',
      );
    final team = FeatureTeam({
      'testing': [Platform.resolvedExecutable, script.path],
    });
    await expectLater(
      team.ask(root, 'testing', {}, const Duration(seconds: 1)),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('a malformed adapter reply cannot approve an implementation', () async {
    final script = File(p.join(root.path, 'reviewer.dart'))
      ..writeAsStringSync('''
import 'dart:io';
import 'dart:convert';
Future<void> main()async{
 final data=jsonDecode(await utf8.decodeStream(stdin));
 print(jsonEncode({'passed':data['role']=='testing','findings':[]}));
}
''');
    final team = FeatureTeam({
      for (final role in ['design', 'testing'])
        role: [Platform.resolvedExecutable, script.path],
    });
    expect(
      (await team.ask(
        root,
        'testing',
        {},
        const Duration(seconds: 20),
      ))['passed'],
      true,
    );
    await expectLater(
      team.ask(root, 'design', {}, const Duration(seconds: 20)),
      throwsFormatException,
    );
  });
}
