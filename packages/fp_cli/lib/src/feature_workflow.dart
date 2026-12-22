import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'feature_agents.dart';
import 'feature_probe.dart';
import 'feature_store.dart';
import 'learned_design.dart';
import 'project_intelligence.dart';
import 'visual_review.dart';

typedef FeatureRequest = Future<FeatureJson> Function(FeatureJson message);

/// No actions are automatically replayed after an incomplete observation.
/// Declared writes may repeat only on a disposable fixture selected by the user.
class FeatureWorkflow {
  FeatureWorkflow(
    this.store,
    this.request, {
    this.team,
    this.repairMemory,
    this.implement = false,
    this.apply = false,
    this.repeatCases = false,
    this.restart = false,
    this.repairs = 1,
    this.tests = 'none',
    this.analyze = false,
    this.timeout = const Duration(minutes: 3),
  });
  final FeatureStore store;
  final FeatureRequest request;
  final FeatureTeam? team;
  final RepairMemory? repairMemory;
  final bool implement, apply, repeatCases, analyze, restart;
  final int repairs;
  final String tests;
  final Duration timeout;

  Future<FeatureJson> run(FeaturePlan plan) =>
      store.exclusive(() => _run(plan));
  Future<FeatureJson> _run(FeaturePlan plan) async {
    if ((apply && team?.builder != true) ||
        (implement && !apply) ||
        repairs < 0 ||
        repairs > 3 ||
        !const {'none', 'affected', 'all'}.contains(tests)) {
      throw const FormatException(
        'Use --apply with a builder team. --implement requires --apply. Allow 0–3 repairs.',
      );
    }
    if (plan.needsRestart != restart) {
      throw const FormatException(
        'Use --restart only with an afterRestart plan. This stops and rebuilds the current app once.',
      );
    }
    if (plan.data['performance'] != null && apply) {
      throw const FormatException(
        'Run profile checks separately after applying and rebuilding edits in debug.',
      );
    }

    final learning = plan.visual['learn'] ?? (implement ? 'suggest' : 'off');
    if (learning != 'off' && plan.data['performance'] != null) {
      throw const FormatException(
        'Learn visual conventions in a debug run separate from profiling.',
      );
    }
    final root = store.root;
    final run = store.startId();
    final timer = Stopwatch()..start();
    final attempts = <FeatureJson>[];
    final edits = FeatureEdits(root);
    final signatures = <String>{};
    final output = <String, dynamic>{
      'run': run,
      'feature': plan.id,
      'status': 'incomplete',
      'attempts': attempts,
      'started': DateTime.now().toUtc().toIso8601String(),
    };
    void stage(String name) {
      output['stage'] = name;
      output['elapsedMs'] = timer.elapsedMilliseconds;
      output['files'] = edits.files;
      output['report'] = store.checkpoint(run, output);
    }

    String? instance, device;
    Future<FeatureJson> probe({
      bool prepare = false,
      bool reload = false,
      String? restartDevice,
    }) async {
      final reply = await request({
        'action': 'feature',
        if (learning != 'off') 'learn': true,
        if (restartDevice != null) ...{
          'restart': true,
          'restartDevice': restartDevice,
        },
        'expectedInstance': ?instance,
        'expectedDevice': ?device,
        'plan': plan.data,
        'prepare': prepare,
        'reload': reload,
      });
      if (reply['ok'] != true || reply['result'] is! FeatureJson) {
        throw StateError(
          'Feature worker unavailable or busy. Inspect session status before retrying.',
        );
      }
      return reply['result'];
    }

    var current = sourceRevision(root);
    final initial = current;
    void verifySources() {
      if (!sameSources(current, sourceRevision(root))) {
        throw StateError(
          'The source changed outside this run. Inspect the worktree and recheck.',
        );
      }
    }

    var skipRollbackReload = false;
    store.begin(run);
    try {
      stage('context');
      var intelligence = await projectIntelligence(root, focus: plan.focus);
      final memory = store.memory(focus: plan.focus);
      final notes = (memory['notes'] as List)
          .where((n) => n['stale'] == false)
          .take(8)
          .toList();
      stage('prepare');
      final prepared = await probe(prepare: true);
      if (prepared['ready'] != true) {
        throw StateError(prepared['reason'] ?? 'Readiness check failed.');
      }
      final restartDevice = prepared['restartDevice'];
      if (restart && (restartDevice is! String || restartDevice.isEmpty)) {
        throw StateError(
          'Restart not supported. Update the session worker and server.',
        );
      }
      instance = prepared['instance'] as String?;
      device = prepared['device'] as String?;
      if (instance == null || device == null) {
        throw StateError(
          'Missing app identity. Rebuild the server and restart the session.',
        );
      }
      final baseline = learning == 'off'
          ? null
          : LearnedDesign(
              prepared['samples'],
              enforce: learning == 'enforce',
              viewCount: (plan.visual['viewports'] as List?)?.length ?? 1,
              spec: plan.visual['designSpec'],
            );
      if (baseline != null) {
        output['designBaseline'] = baseline.summary;
        if (baseline.enforce && baseline.unavailable != null) {
          throw StateError(baseline.unavailable!);
        }
      }
      output['app'] = prepared['app'];
      final patterns = selectedPatterns(plan.visual);
      if (patterns.isNotEmpty) output['designPatterns'] = patterns;
      final shared = repairMemory;
      if (shared != null) {
        try {
          final history = shared.recall(plan.visual);
          if (history.isNotEmpty) output['repairHistory'] = history;
        } on Object {
          output['repairHistoryUnavailable'] = true;
        }
      }
      final roleInput = {
        'id': plan.id,
        'brief': plan.brief,
        'focus': ?plan.focus,
        'criteria': [for (final c in plan.data['cases'] as List) c['name']],
        'controls': plan.controls,
        if (restart)
          'persistence': [for (final c in plan.data['afterRestart']) c['name']],
        'visual': plan.visual,
        if (patterns.isNotEmpty) 'designPatterns': patterns,
        'designBaseline': ?baseline?.summary,
        'repairHistory': ?output['repairHistory'],
        'performance': ?plan.data['performance'],
        'app': prepared['app'],
        'references': prepared['references'],
        'knowledge': notes,
      };
      output['references'] = prepared['references'];
      final max = apply ? repairs : 0;
      for (var index = 0; index <= max; index++) {
        verifySources();
        final change = index > 0 || implement;
        final attempt = <String, dynamic>{'number': index + 1, 'passed': false};
        final previous = attempts.lastOrNull;
        List? proposalEdits;
        attempts.add(attempt);
        if (change) {
          stage(index == 0 ? 'implement' : 'repair');
          final proposal = await team!.ask(root, 'builder', {
            ...roleInput,
            'context': intelligence,
            'attempt': index + 1,
            'phase': index == 0 ? 'implement' : 'repair',
            'evidence': ?previous,
          }, timeout);
          final files = edits.apply(proposal['edits'], current);
          attempt['edited'] = files;
          proposalEdits = proposal['edits'];
          current = sourceRevision(root);
          intelligence = await projectIntelligence(
            root,
            focus: plan.focus,
            changes: edits.files,
          );
        }
        verifySources();
        roleInput['knowledge'] = store
            .memory(focus: plan.focus)['notes']
            .where((n) => n['stale'] == false)
            .take(8)
            .toList();
        attempt['impact'] = intelligence['impact'];
        stage('verify');
        // If the worker exits during an action, do not trigger a second one.
        skipRollbackReload = true;
        final evidence = <String, dynamic>{...await probe(reload: change)};
        if (evidence['instance'] != instance || evidence['device'] != device) {
          throw StateError(
            evidence['reason'] ?? 'The app changed during review.',
          );
        }
        if (evidence['incomplete'] == false) baseline?.compare(evidence);
        skipRollbackReload = evidence['incomplete'] != false;
        attempt['evidence'] = evidence;
        verifySources();
        if (evidence['incomplete'] != false || evidence['passed'] is! bool) {
          output['reason'] = evidence['reason'] ?? 'Incomplete evidence.';
          break;
        }
        stage('checks');
        final commands = await runQualityCommands(
          root,
          intelligence,
          tests: tests,
          analyze: analyze,
          timeout: timeout,
        );
        attempt['quality'] = commands;
        verifySources();

        if (restart &&
            evidence['passed'] == true &&
            commands['passed'] == true) {
          stage('restart');
          skipRollbackReload = true;
          final timer = Stopwatch()..start();
          final fresh = await probe(restartDevice: restartDevice as String);
          if (fresh['incomplete'] == false) baseline?.compare(fresh);
          evidence['restart'] = {
            ...fresh,
            'elapsedMs': timer.elapsedMilliseconds,
          };
          final next = fresh['instance'];
          verifySources();
          if (fresh['restarted'] != true ||
              fresh['previousInstance'] != instance ||
              next is! String ||
              next.isEmpty ||
              next == instance ||
              fresh['device'] != restartDevice ||
              fresh['incomplete'] != false ||
              fresh['passed'] is! bool) {
            evidence['passed'] = false;
            evidence['incomplete'] = true;
            output['reason'] =
                fresh['reason'] ??
                'Fresh process verification was inconclusive.';
            break;
          }
          instance = next;
          device = restartDevice;
          skipRollbackReload = false;
          evidence['passed'] = fresh['passed'];
          if (fresh['passed'] != true) {
            evidence['failure'] =
                fresh['failure'] ?? 'Post-restart verification failed.';
          }
        }
        final reviews = <String, dynamic>{};
        if (team?.reviewers.isNotEmpty == true) {
          stage('review');
          // Each specialist sees the same evidence and no other reviewer’s
          // verdict. Only the builder can propose an edit in the next round.
          final results = await Future.wait([
            for (final role in team!.reviewers)
              team!
                  .ask(root, role, {
                    ...roleInput,
                    'context': intelligence,
                    'attempt': index + 1,
                    'evidence': evidence,
                    'quality': commands,
                  }, timeout)
                  .then((value) => MapEntry(role, value)),
          ]);
          reviews.addEntries(results);
          verifySources();
        }
        attempt['reviews'] = reviews;
        final passed =
            evidence['passed'] == true &&
            commands['passed'] == true &&
            reviews.values.every((r) => r['passed'] == true);
        attempt['passed'] = passed;
        if (shared != null && previous != null && proposalEdits != null) {
          try {
            final signals = shared.outcomes(
              previous['evidence'],
              evidence,
              proposalEdits,
              passed: passed,
            );
            if (signals.isNotEmpty) {
              shared.save(signals, passed: passed);
              attempt['repairSignals'] = signals.toList();
            }
          } on Object {
            // Optional history must never trigger rollback or a replay.
            output['repairHistoryUnavailable'] = true;
          }
        }
        if (passed) {
          output['status'] = 'passed';
          break;
        }
        output['status'] = 'failed';
        if (evidence.containsKey('restart')) {
          output['reason'] =
              'Review the fresh process evidence. Restarts are never replayed.';
          break;
        }
        if (index == max) {
          output['reason'] = apply
              ? 'Repair budget exhausted.'
              : 'Review the evidence and fix the failed checks.';
          break;
        }
        if (!plan.canRepeat && !repeatCases) {
          output['reason'] =
              'Actions were checked once. Repeating them requires a disposable fixture and --repeat-cases.';
          break;
        }
        final signature = sha256
            .convert(
              utf8.encode(
                jsonEncode([
                  evidence['failure'],
                  evidence['errors'],
                  evidence['visual']?['findings'],
                  evidence['cases']?['phases'],
                  commands,
                  reviews,
                ]),
              ),
            )
            .toString();
        if (!signatures.add(signature)) {
          output['reason'] =
              'The same failure persisted after repair. Stopping to avoid a loop.';
          break;
        }
        output['status'] = 'incomplete';
      }
    } on StateError catch (e) {
      output['reason'] = e.message.takeFeature(512);
    } on TimeoutException {
      output['reason'] =
          'Timed out. Inspect the target and worktree before another action.';
    } on FormatException {
      output['reason'] =
          'Invalid agent edits, reviewer reply or app evidence. Inspect the current step.';
    } on Object {
      output['reason'] =
          'The operation could not be confirmed. Check session status, adapter and app state.';
    } finally {
      if (output['status'] != 'passed' && edits.files.isNotEmpty) {
        final conflicts = edits.rollback();
        output['rollback'] = {
          'restored': conflicts.isEmpty,
          'conflicts': conflicts,
        };
        if (conflicts.isEmpty && !skipRollbackReload) {
          try {
            if (!sameSources(initial, sourceRevision(root))) {
              throw StateError('New external changes will not be loaded.');
            }
            final reloaded = await request({
              'action': 'call',
              'expectedInstance': instance,
              'expectedDevice': device,
              'tool': 'hot_reload',
              'arguments': <String, dynamic>{},
            });
            output['rollback']['reloaded'] = reloaded['ok'] == true;
          } on Object {
            output['rollback']['reloaded'] = false;
          }
        }
        if (output['rollback']['reloaded'] != true) {
          output['status'] = 'incomplete';
        }
      }
    }
    output['passed'] = output['status'] == 'passed';
    output['lastStage'] = output['stage'];
    final inspect =
        (skipRollbackReload && !plan.canRepeat) ||
        (output['rollback'] != null && output['rollback']['reloaded'] != true);
    if (inspect) output['needsInspection'] = true;
    stage('finished');
    if (!inspect) store.acknowledge(run);
    try {
      store.record({
        'id': plan.id,
        'run': run,
        'status': output['status'],
        'attempts': attempts.length,
        'elapsedMs': timer.elapsedMilliseconds,
        'at': output['started'],
      });
    } on Object {
      // A failed history update must never turn a completed edit into a retry.
      output['historySaved'] = false;
    }
    return output;
  }
}
