import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../feature_agents.dart';
import '../feature_checks.dart';
import '../feature_probe.dart';
import '../feature_preparation.dart';
import '../feature_planner.dart';
import '../feature_store.dart';
import '../feature_workflow.dart';
import '../learned_design.dart';
import '../project_intelligence.dart';
import '../session.dart';
import '../visual_review.dart';
import 'mcp_command.dart';

// Full per-viewport measurements live in the saved evidence. Keep the
// agent-facing summary proportional to cases, even with several states.
List<FeatureJson> _shortCheckpoints(List checkpoints) => [
  for (final item in checkpoints)
    {
      'phase': item['phase'],
      'passed': item['passed'],
      'incomplete': item['incomplete'],
      'samples': [
        for (final state in item['states']) ...?state['measurements'] as List?,
      ].length,
    },
];

// Preview IDs are local to their session. Keep them grouped with the
// relevant target instead of reporting a single device's measurements.
FeatureJson _shortTargets(Map prepared, Map? measured) => {
  for (final name in prepared.keys)
    name: _shortTarget(prepared[name], measured?[name]),
};

FeatureJson _shortTarget(Map prepared, Map? evidence) {
  final visual = evidence?['visual'];
  final findings = visual?['findings'] as List? ?? const [];
  return {
    'device': ?prepared['device'],
    'platform': ?prepared['app']?['platform'],
    'ready': prepared['ready'],
    'reason': ?evidence?['reason'] ?? prepared['reason'],
    'passed': ?evidence?['passed'],
    'incomplete': ?evidence?['incomplete'],
    'casesPassed': ?evidence?['cases']?['completed'],
    'totalCases': ?evidence?['cases']?['total'],
    'failure': ?evidence?['failure'],
    'diagnosis': ?evidence?['diagnosis'],
    'designMemory': ?evidence?['visual']?['designMemory'],
    if (evidence?['errors'] case final List errors when errors.isNotEmpty)
      'errors': FeatureCommand._shortErrors(errors),
    if (visual?['checkpoints'] case final List checkpoints)
      'checkpoints': _shortCheckpoints(checkpoints),
    if (findings.isNotEmpty)
      'findings': [
        ...findings.where((e) => e['severity'] != 'advisory'),
        ...findings.where((e) => e['severity'] == 'advisory'),
      ].take(5).toList(),
    'artifacts': ?visual?['artifacts'],
  };
}

class FeatureCommand extends Command<void> {
  @override
  String get name => 'feature';
  @override
  String get description =>
      'Discover app conventions, coordinate agents and verify features. Use patterns, context, design save|show|forget ID, design list, plan FILE, remember ID, forget ID, check EDITS_FILE, brief FILE, preflight FILE, run FILE, show RUN_ID or acknowledge RUN_ID.';
  FeatureCommand() {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        defaultsTo: '.',
        help: 'Flutter app root.',
      )
      ..addOption(
        'name',
        defaultsTo: 'default',
        help: 'Existing fp session name for live checks.',
      )
      ..addMultiOption(
        'also',
        splitCommas: false,
        help:
            'Additional named writer session for checkpointed assertions. Repeat for each target.',
      )
      ..addOption(
        'out',
        help: 'Write a new feature plan to this path. Default: stdout.',
      )
      ..addOption(
        'plan',
        valueHelp: 'FILE',
        help:
            'Compare a feature check draft with the visual designSpec in this feature plan.',
      )
      ..addOption('focus', help: 'Symbol or app file to prioritize in context.')
      ..addMultiOption(
        'changed',
        splitCommas: false,
        help:
            'Changed app path. Repeat for multiple paths. Defaults to Git changes.',
      )
      ..addOption(
        'kind',
        allowed: ['decision', 'pattern', 'pitfall'],
        defaultsTo: 'decision',
      )
      ..addOption(
        'scope',
        help: 'Tie a note or named design reference to this app file revision.',
      )
      ..addFlag(
        'design-memory',
        defaultsTo: true,
        help:
            'Use saved project styles for context, planning and review. Disable for an independent run.',
      )
      ..addOption(
        'save-design',
        help:
            'On success, save the final audited screen from the primary session under this design ID.',
      )
      ..addOption('note', help: 'Non-sensitive project note to remember.')
      ..addOption(
        'team',
        help:
            'Explicit trusted local adapter argv file. Programs run with your privileges.',
      )
      ..addFlag(
        'apply',
        negatable: false,
        help:
            'Allow a builder to propose exact source edits. Failed changes are rolled back.',
      )
      ..addFlag(
        'repair-memory',
        negatable: false,
        help:
            'Share local counts of measured repair outcomes across projects. No source or app data.',
      )
      ..addFlag(
        'implement',
        negatable: false,
        help: 'Build before the first verification. Requires --apply.',
      )
      ..addFlag(
        'fix-style',
        negatable: false,
        help:
            'Spend the first repair on restoring a single measured style regression when possible. Requires --apply --implement and visual.learn "enforce".',
      )
      ..addMultiOption(
        'require-style',
        allowed: FeatureWorkflow.styleProperties,
        help:
            'With --fix-style, stop before editing if the starting screen has no measured convention for a required property.',
      )
      ..addFlag(
        'compare-repairs',
        negatable: false,
        help:
            'Compare 2 or 3 independent repairs against original checkpointed assertions. Requires --apply.',
      )
      ..addOption('repairs', allowed: ['0', '1', '2', '3'], defaultsTo: '1')
      ..addFlag(
        'restart',
        negatable: false,
        help: 'Allow one verified process restart for an afterRestart plan.',
      )
      ..addOption(
        'reopen',
        valueHelp: 'FILE',
        help:
            'Allow one guarded recheck after an initState change. Supply type, close and open in JSON. Requires --apply --repeat-cases.',
      )
      ..addFlag(
        'repeat-cases',
        negatable: false,
        help:
            'Allow replayable UI actions after a repair on a disposable fixture.',
      )
      ..addOption(
        'tests',
        allowed: ['none', 'affected', 'all'],
        defaultsTo: 'none',
        help: 'Run local Flutter tests. Unknown impact falls back to all.',
      )
      ..addFlag(
        'analyze',
        negatable: false,
        help: 'Run dart analyze lib as a gate.',
      )
      ..addOption(
        'timeout',
        defaultsTo: '180',
        help: 'Seconds per adapter or local test command, 1–1800.',
      )
      ..addFlag(
        'agent-stats',
        negatable: false,
        help:
            'Record per-role timing and reported model token counts with a team. Use run or plan --out.',
      )
      ..addFlag('json', negatable: false, help: 'Print compact JSON.');
  }

  Future<FeatureJson> _input(String path) async {
    final stream = path == '-' ? stdin : File(path).openRead();
    final data = <int>[];
    await for (final chunk in stream) {
      if (data.length + chunk.length > sessionInputLimit) {
        throw const FormatException('Input exceeds 1 MiB.');
      }
      data.addAll(chunk);
    }
    final object = jsonDecode(utf8.decode(data));
    if (object is! FeatureJson) {
      throw const FormatException('Expected a JSON object.');
    }
    return object;
  }

  // Surface the actual blocker even if all visible controls passed. The
  // complete entries stay in the run report.
  static List<FeatureJson> _shortErrors(List errors) => [
    for (final row in errors.whereType<Map>().take(3))
      {
        for (final key in [
          'kind',
          'message',
          'location',
          'duringReview',
          'viewport',
        ])
          if (row[key] case final String text) key: text.takeFeature(220),
      },
  ];

  Future<FeatureJson> _dispatch() async {
    final args = argResults!;
    final stats = args['agent-stats'] == true ? AgentStats() : null;
    if ((args['require-style'] as List).isNotEmpty &&
        args['fix-style'] != true) {
      usageException('Use --require-style with --fix-style.');
    }
    if (args['fix-style'] == true && args.rest.firstOrNull != 'run') {
      usageException('Use --fix-style with feature run.');
    }
    final planPath = args['plan'] as String?;
    if (planPath != null &&
        (args.rest.firstOrNull != 'check' || planPath == '-')) {
      usageException('Use --plan FILE with feature check EDITS_FILE.');
    }
    final reopenFile = args['reopen'] as String?;
    if (reopenFile != null &&
        (args.rest.firstOrNull != 'run' ||
            reopenFile == '-' ||
            args['repeat-cases'] != true ||
            args['apply'] != true)) {
      usageException(
        'Use --reopen FILE with feature run --apply --repeat-cases on a disposable fixture.',
      );
    }
    if (stats != null &&
        (args['team'] == null ||
            !(args.rest.firstOrNull == 'run' ||
                args.rest.firstOrNull == 'plan' && args['out'] != null))) {
      usageException('Use --agent-stats with --team for run or plan --out.');
    }
    if (args['save-design'] != null &&
        (args.rest.isEmpty || args.rest.first != 'run')) {
      usageException('Use --save-design ID with feature run.');
    }
    final others = (args['also'] as List).cast<String>();
    if (others.isNotEmpty &&
        (args.rest.isEmpty ||
            !{'preflight', 'run'}.contains(args.rest.first) ||
            others.toSet().length != others.length)) {
      usageException(
        'Use distinct --also names with feature preflight or run.',
      );
    }
    if (args.rest case ['patterns']) {
      return {
        'patterns': designPatterns,
        'visual': {
          'designSpec': {
            'composition': [
              {
                'check': 'emptyState',
                'keys': ['empty.title', 'empty.body'],
              },
              {
                'check': 'primaryAction',
                'keys': ['create'],
              },
            ],
          },
        },
      };
    }
    final root = Directory(
      Directory(args['project-root']).resolveSymbolicLinksSync(),
    );
    if (!File(p.join(root.path, 'pubspec.yaml')).existsSync()) {
      usageException('Select a Flutter app with -p.');
    }
    final store = FeatureStore(root);
    final focus = args['focus'] as String?;
    final designs = DesignMemory(store);
    switch (args.rest) {
      case ['design', 'save', final id]:
        final name = args['name'] as String;
        if (!FeaturePlan.validId.hasMatch(name)) {
          usageException('Use a valid session name.');
        }
        final session = SessionFiles(
          root.path,
          name,
          McpInstallCommand.homeDir,
        );
        return store.exclusive(() async {
          final scope = args['scope'] as String?;
          designs.checkSave(id, scope: scope);
          if (store.pending != null) {
            throw StateError(
              'Inspect the interrupted feature run before saving a design.',
            );
          }
          final before = sourceRevision(root);
          final captured = await session.request({'action': 'design'});
          if (captured['ok'] != true) {
            throw StateError(
              captured['reason'] ??
                  'Cannot capture the screen. Check session status and restart the worker with the updated CLI.',
            );
          }
          if (!sameSources(before, sourceRevision(root))) {
            throw StateError(
              'App source changed during capture. Reload before saving.',
            );
          }
          return {
            'ok': true,
            ...designs.save(id, captured['samples'], scope: scope),
          };
        });
      case ['design', 'list']:
        final design = designs.recall(focus: focus);
        return {'ok': true, 'references': design.screens, ...design.summary};
      case ['design', 'show', final id]:
        final design = designs.recall(id: id);
        return {
          'ok': true,
          'reference': design.screens.single,
          ...design.describe(all: true),
        };
      case ['design', 'forget', final id]:
        return store.exclusive(() async {
          designs.forget(id);
          return {'ok': true, 'removed': id};
        });
      case ['plan', final path]:
        final brief = await _input(path);
        final dest = args['out'] as String?;
        final teamPath = args['team'] as String?;
        if (dest != null &&
            FileSystemEntity.typeSync(dest, followLinks: false) !=
                FileSystemEntityType.notFound) {
          throw StateError('Plan output exists. Choose a new path.');
        }
        final seconds = int.tryParse(args['timeout']) ?? 0;
        if (seconds < 1 || seconds > 1800 || teamPath == '-') {
          usageException(
            'Use a timeout of 1–1800 seconds and a trusted team file by path.',
          );
        }
        final team = teamPath == null || brief.containsKey('criteria')
            ? null
            : FeatureTeam(await _input(teamPath), stats: stats);
        final plan = await generatePlan(
          brief,
          store,
          team: team,
          useDesignMemory: args['design-memory'],
          timeout: Duration(seconds: seconds),
        );
        final bytes = planBytes(plan);
        if (dest == null) return plan.data;
        final file = File(dest);
        file.createSync(exclusive: true);
        file.writeAsBytesSync(bytes, flush: true);
        return {
          'ok': true,
          'plan': file.path,
          'agentStats': ?stats?.report,
          'cases': plan.phases.length,
          'requiresRestart': plan.needsRestart,
          if (plan.needsRestart) 'readbackCases': plan.readback.phases.length,
          'preflight': 'fp feature preflight "${file.path}" --json',
        };
      case ['context']:
        final design = args['design-memory']
            ? designs.available(focus: focus)
            : ProjectDesign(focus);
        final changes = (args['changed'] as List).cast<String>();
        return {
          'ok': true,
          ...await projectIntelligence(
            root,
            changes: changes.isEmpty ? null : changes,
            focus: focus,
          ),
          'memory': store.memory(focus: focus),
          if (design.exists) 'designMemory': design.summary,
          'planning': {
            'plan':
                'fp feature plan criteria.json --out plan.json generates exact checks. Use reopen for persisted values.',
            'references':
                'Optional. Only existing, visible controls before editing. Use steps for new controls.',
            'cases':
                'End each case with assert_widget. Set review to true to audit before cleanup.',
            'check':
                'fp feature preflight plan.json --json checks current references without editing or running cases.',
          },
        };
      case ['remember', final id]:
        if (args['note'] == null) {
          usageException('Pass --note with non-sensitive text.');
        }
        return store.exclusive(() async {
          store.note(
            id,
            text: args['note'],
            kind: args['kind'],
            scope: args['scope'],
          );
          return {'ok': true, 'saved': id};
        });
      case ['forget', final id]:
        return store.exclusive(() async {
          store.note(id);
          return {'ok': true, 'removed': id};
        });
      case ['acknowledge', final id]:
        return store.exclusive(() async {
          store.acknowledge(id);
          return {'ok': true, 'acknowledged': id, 'replayed': false};
        });
      case ['check', final path]:
        final draft = await _input(path);
        if (draft.length != 1 || draft['edits'] is! List) {
          throw const FormatException(
            'Supply one builder JSON object with an edits array.',
          );
        }
        final plan = planPath == null
            ? null
            : FeaturePlan(await _input(planPath));
        final clock = Stopwatch()..start();
        try {
          final edits = FeatureEdits(root, visual: plan?.visual ?? const {});
          final files = edits.check(draft['edits']);
          return {
            'ok': true,
            'checked': files,
            if (edits.layoutHints.isNotEmpty) 'layoutHints': edits.layoutHints,
            if (edits.reloadHints.isNotEmpty) 'reloadHints': edits.reloadHints,
            'written': false,
            'elapsedMs': clock.elapsedMilliseconds,
          };
        } on ProposalRejected catch (error) {
          exitCode = 1;
          return {
            'ok': false,
            'written': false,
            'issues': error.issues,
            'elapsedMs': clock.elapsedMilliseconds,
          };
        }
      case ['show', final id]:
        return store.readRun(id);
      case ['brief', final path]:
        final plan = FeaturePlan(await _input(path));
        final index = await projectIntelligence(
          root,
          focus: plan.focus,
          designSpec: plan.visual['designSpec'],
        );
        final prepared = FeaturePreparation.build(root, plan, index);
        final design = args['design-memory']
            ? designs.available(focus: plan.focus)
            : ProjectDesign(plan.focus);
        return {
          'ok': true,
          'feature': plan.id,
          'controls': plan.controls,
          'preparation': prepared.advice,
          if (plan.exercisesTextFields) 'fieldGuidance': fieldGuidance,
          'context': prepared.context,
          if (design.exists) 'designMemory': design.summary,
          if (args['repair-memory'])
            'repairHistory': RepairMemory(Directory(McpInstallCommand.homeDir))
                .recall(
                  plan.checkpointSpec(plan.lastPhaseName),
                  textFields: plan.exercisesTextFields,
                ),
        };
      case ['preflight' || 'run', final path]:
        final plan = FeaturePlan(await _input(path));
        final name = args['name'] as String;
        final seconds = int.tryParse(args['timeout']) ?? 0;
        final home = McpInstallCommand.homeDir;
        if (!p.isAbsolute(home) ||
            !FeaturePlan.validId.hasMatch(name) ||
            seconds < 1 ||
            seconds > 1800) {
          usageException(
            'Use an absolute FlutterPilot home, a valid session name and a timeout of 1–1800 seconds.',
          );
        }
        final session = SessionFiles(root.path, name, home);
        final also = {
          for (final other in others)
            other: SessionFiles(root.path, other, home).request,
        };
        if (args.rest.first == 'preflight' && also.isNotEmpty) {
          final prepared = await FeatureFleet(
            name,
            session.request,
            also,
          ).prepare(plan, inspectScreen: true);
          final ready = prepared['ready'] == true;
          if (!ready) exitCode = 1;
          return {
            'ok': ready,
            'feature': plan.id,
            'phases': plan.phases.length,
            'checkpoints': plan.checkpoints.keys.toList(),
            'repeatable': plan.canRepeat,
            'targets': prepared['targets'],
            'reason': ?prepared['reason'],
          };
        }
        if (args.rest.first == 'preflight') {
          final reply = await session.request({
            'action': 'feature',
            'plan': plan.data,
            'prepare': true,
            'inspectScreen': true,
          });
          final result = reply['result'];
          final ok =
              reply['ok'] == true &&
              result is FeatureJson &&
              result['ready'] == true;
          if (!ok) exitCode = 1;
          return {
            'ok': ok,
            'feature': plan.id,
            'phases': plan.phases.length,
            if (plan.checkpoints.isNotEmpty)
              'checkpoints': plan.checkpoints.keys.toList(),
            'repeatable': plan.canRepeat,
            if (plan.needsRestart) ...{
              'requiresRestart': true,
              'restartDevice': ?result?['restartDevice'],
              'readbackCases': plan.readback.phases.length,
            },
            if (ok)
              'preparation': FeaturePreparation.build(
                root,
                plan,
                await projectIntelligence(
                  root,
                  focus: plan.focus,
                  designSpec: plan.visual['designSpec'],
                ),
                app: result['app'],
                screenReview: result['screenReview'],
              ).advice,
            'references': ?result?['references'],
            'missingReferences': ?result?['missingReferences'],
            if (!ok)
              'reason':
                  result?['reason'] ??
                  reply['text'] ??
                  'Check the writer session.',
          };
        }
        final teamPath = args['team'] as String?;
        if (teamPath == '-') {
          usageException('Choose a trusted team file by path.');
        }
        final team = teamPath == null
            ? null
            : FeatureTeam(await _input(teamPath), stats: stats);
        final runner = FeatureWorkflow(
          store,
          session.request,
          sessionName: name,
          saveDesign: args['save-design'],
          useDesignMemory: args['design-memory'],
          designScope: args['scope'],
          also: also,
          team: team,
          repairMemory: args['repair-memory']
              ? RepairMemory(Directory(home))
              : null,
          analyze: args['analyze'],
          tests: args['tests'],
          apply: args['apply'],
          implement: args['implement'],
          fixStyle: args['fix-style'],
          requireStyle: (args['require-style'] as List).cast<String>().toSet(),
          repairs: int.parse(args['repairs']),
          compareRepairs: args['compare-repairs'],
          repeatCases: args['repeat-cases'],
          reopen: reopenFile == null
              ? null
              : FeatureReopen(await _input(reopenFile)),
          restart: args['restart'],
          timeout: Duration(seconds: seconds),
        );
        final result = await runner.run(plan);
        if (result['passed'] != true) exitCode = 1;
        final attempts = result['attempts'] as List;
        final last = attempts.isEmpty ? null : attempts.last;
        final evidence = last?['evidence'];
        return {
          'ok': result['passed'],
          'status': result['status'],
          'run': result['run'],
          'attempts': attempts.length,
          if (stats != null)
            'agentStats': {
              ...stats.summary,
              'firstPass': ?result['agentStats']?['firstPass'],
            },
          'layoutReviews': ?result['layoutReviews'],
          'comparison': ?result['comparison'],
          'styleCorrection': ?result['styleCorrection'],
          'styleCoverage': ?result['styleCoverage'],
          'rejectedProposals': ?result['rejectedProposals'],
          'rejected': ?last?['rejected'],
          'reloadHints': ?last?['reloadHints'],
          'layoutHints': ?last?['layoutHints'],
          'diagnosis': ?evidence?['diagnosis'],
          'recheck': ?result['recheck'],
          'recheckAdvice': ?last?['recheckAdvice'],
          if (result['targets'] case final Map targets)
            'targets': _shortTargets(targets, evidence?['targets']),
          'elapsedMs': result['elapsedMs'],
          'files': result['files'],
          'report': result['report'],
          'reason': ?result['reason'],
          'stage': result['lastStage'],
          'learning': ?evidence?['visual']?['learning'],
          'savedDesign': ?result['savedDesign'],
          'designMemory': ?evidence?['visual']?['designMemory'],
          'designMemoryUnavailable': ?result['designMemoryUnavailable'],
          'states': ?evidence?['visual']?['states'],
          if (evidence?['visual']?['checkpoints'] case final List checkpoints)
            'checkpoints': _shortCheckpoints(checkpoints),
          'repairHistory': ?result['repairHistory'],
          'repairHistoryUnavailable': ?result['repairHistoryUnavailable'],
          'repairSignals': ?last?['repairSignals'],
          'needsInspection': ?result['needsInspection'],
          'rollback': ?result['rollback'],
          'casesPassed': ?evidence?['cases']?['completed'],
          'totalCases': ?evidence?['cases']?['total'],
          'failure': ?evidence?['failure'],
          if (evidence?['errors'] case final List errors when errors.isNotEmpty)
            'errors': _shortErrors(errors),
          if (evidence?['restart'] case final Map fresh)
            'restart': {
              'passed': fresh['passed'],
              'incomplete': fresh['incomplete'],
              'device': ?fresh['device'],
              'elapsedMs': fresh['elapsedMs'],
              'casesPassed': ?fresh['cases']?['completed'],
              'totalCases': ?fresh['cases']?['total'],
              'failure': ?fresh['failure'],
              'diagnosis': ?fresh['diagnosis'],
              'designMemory': ?fresh['visual']?['designMemory'],
              if (fresh['errors'] case final List errors when errors.isNotEmpty)
                'errors': _shortErrors(errors),
              if (fresh['visual']?['checkpoints'] case final List checkpoints)
                'checkpoints': _shortCheckpoints(checkpoints),
              'findings': ?fresh['visual']?['findings'],
              'artifacts': ?fresh['visual']?['artifacts'],
            },
          if (evidence?['visual']?['findings'] case final List findings)
            'findings': [
              ...findings.where((e) => e['severity'] != 'advisory'),
              ...findings.where((e) => e['severity'] == 'advisory'),
            ].take(5).toList(),
          'artifacts': ?evidence?['visual']?['artifacts'],
          'performance': ?evidence?['performance'],
          'quality': ?last?['quality'],
          'reviews': ?last?['reviews'],
        };
      default:
        usageException(description);
    }
  }

  @override
  Future<void> run() async {
    final compact = argResults!['json'] == true;
    FeatureJson result;
    try {
      result = await _dispatch();
    } on UsageException {
      rethrow;
    } on Object catch (e) {
      exitCode = 1;
      result = {
        'ok': false,
        'reason': switch (e) {
          FormatException() => e.message,
          StateError() => e.message,
          FileSystemException() =>
            'Check project, plan and session paths, then run fp session status.',
          _ => 'Feature command unavailable. Check arguments and app session.',
        },
      };
    }
    stdout.writeln(
      compact
          ? jsonEncode(result)
          : const JsonEncoder.withIndent('  ').convert(result),
    );
  }
}
