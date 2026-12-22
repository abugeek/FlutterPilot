import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'feature_agents.dart';
import 'feature_checks.dart';
import 'feature_probe.dart';
import 'feature_preparation.dart';
import 'feature_store.dart';
import 'learned_design.dart';
import 'project_intelligence.dart';
import 'visual_review.dart';

part 'feature_fleet.dart';
part 'repair_comparison.dart';

typedef FeatureRequest = Future<FeatureJson> Function(FeatureJson message);

// Comparison fingerprints are useful only to the local selector. Keep
// the actual issue counts and layout measurements in agent requests.
FeatureJson _agentEvidence(FeatureJson evidence) {
  final visual = evidence['visual'];
  return {
    ...evidence,
    if (evidence['targets'] case final Map targets)
      'targets': {
        for (final e in targets.entries) e.key: _agentEvidence(e.value),
      },
    if (evidence['evidence'] case final FeatureJson nested)
      'evidence': _agentEvidence(nested),
    if (visual is Map && visual['checkpoints'] is List)
      'visual': {
        ...visual,
        'checkpoints': [
          for (final screen in visual['checkpoints'])
            if (screen is Map && screen['states'] is List)
              {
                ...screen,
                'states': [
                  for (final state in screen['states'])
                    if (state is Map)
                      {...state}..remove('sharedStyles')
                    else
                      state,
                ],
              }
            else
              screen,
        ],
      },
  };
}

/// No actions are automatically replayed after an incomplete observation.
/// Declared writes may repeat only on a disposable fixture selected by the user.
class FeatureWorkflow {
  FeatureWorkflow(
    this.store,
    this.request, {
    this.team,
    this.sessionName = 'default',
    this.also = const {},
    this.repairMemory,
    this.saveDesign,
    this.useDesignMemory = true,
    this.designScope,
    this.implement = false,
    this.fixStyle = false,
    this.requireStyle = const {},
    this.apply = false,
    this.repeatCases = false,
    this.reopen,
    this.restart = false,
    this.repairs = 1,
    this.compareRepairs = false,
    this.tests = 'none',
    this.analyze = false,
    this.timeout = const Duration(minutes: 3),
  });
  final FeatureStore store;
  final FeatureRequest request;
  final String sessionName;
  final Map<String, FeatureRequest> also;
  final FeatureTeam? team;
  final RepairMemory? repairMemory;
  final String? saveDesign, designScope;
  final bool useDesignMemory;
  final bool implement, apply, repeatCases, analyze, restart, fixStyle;
  final FeatureReopen? reopen;
  static const styleProperties = {
    'padding',
    'margin',
    'type',
    'gap',
    'spacing',
    'runSpacing',
    'radius',
  };
  final Set<String> requireStyle;
  final int repairs;
  final bool compareRepairs;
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
    if (team?.reviewsLayout == true && !implement) {
      throw const FormatException(
        'Layout review requires --apply --implement.',
      );
    }
    if (requireStyle.isNotEmpty &&
        (!fixStyle || !styleProperties.containsAll(requireStyle))) {
      throw const FormatException(
        'Use --require-style with --fix-style and a supported style property.',
      );
    }
    if (fixStyle &&
        (!implement ||
            !apply ||
            repairs < 1 ||
            !plan.canRepeat ||
            plan.visual['learn'] != 'enforce' ||
            ((plan.visual['viewports'] as List?)?.length ?? 1) != 1 ||
            compareRepairs ||
            also.isNotEmpty ||
            reopen != null ||
            restart)) {
      throw const FormatException(
        'Use --fix-style with --apply --implement, at least one repair, visual.learn "enforce" and one assertion-only session and viewport.',
      );
    }
    if (reopen != null) {
      if (!apply ||
          !repeatCases ||
          compareRepairs ||
          also.isNotEmpty ||
          restart) {
        throw const FormatException(
          'Use --reopen with --apply --repeat-cases on one disposable session without restart or comparison.',
        );
      }
      reopen!.validate(plan);
    }
    if (compareRepairs &&
        (!apply ||
            implement ||
            repairs < 2 ||
            !plan.canRepeat ||
            plan.checkpoints.length != plan.phases.length)) {
      throw const FormatException(
        'Use --compare-repairs with --apply, 2 or 3 repairs and an assertion-only plan with every case checkpointed. No implementation, replay, setup or restart.',
      );
    }
    if (also.isNotEmpty &&
        (apply && !compareRepairs ||
            !plan.canRepeat ||
            plan.checkpoints.length != plan.phases.length)) {
      throw const FormatException(
        'Use --also with checkpointed assertions only. Edits require --compare-repairs.',
      );
    }
    final fleet = also.isEmpty
        ? null
        : FeatureFleet(sessionName, request, also);
    final comparison = compareRepairs ? _RepairComparison(plan) : null;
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
    final designs = DesignMemory(store);
    final designId = saveDesign;
    if (designId != null) {
      if (plan.data['performance'] != null) {
        throw const FormatException(
          'Save a design reference during a debug run.',
        );
      }
      designs.checkSave(designId, scope: designScope);
    }
    final design = !useDesignMemory
        ? ProjectDesign(plan.focus)
        : designs.available(focus: plan.focus, spec: plan.visual['designSpec']);
    bool collectDesign() =>
        designId != null || design.active && plan.data['performance'] == null;
    final fits = <String, DesignFit>{};
    Object? finalSamples;
    void observe(String name, FeatureJson result) {
      if (!collectDesign() || result['incomplete'] != false) return;
      final visual = result['visual'];
      if (name == sessionName) {
        finalSamples =
            visual is Map &&
                visual['passed'] == true &&
                visual['incomplete'] == false
            ? visual['samples']
            : null;
      }
      final fit = design.compare(result);
      if (fit != null) fits[name] = fit;
      if (learning == 'off' && result['visual'] is FeatureJson) {
        result['visual'] = {...result['visual'] as FeatureJson}
          ..remove('samples');
      }
    }

    final run = store.startId();
    final timer = Stopwatch()..start();
    final attempts = <FeatureJson>[];
    FeatureEdits drafts() => FeatureEdits(root, visual: plan.visual);
    var edits = drafts();
    final signatures = <String>{};
    final output = <String, dynamic>{
      'run': run,
      'feature': plan.id,
      'status': 'incomplete',
      'attempts': attempts,
      'comparison': ?comparison?.summary,
      'started': DateTime.now().toUtc().toIso8601String(),
    };
    void stage(String name) {
      final stats = team?.stats;
      if (stats != null) {
        output['agentStats'] = {
          ...stats.report,
          if (implement &&
              attempts.isNotEmpty &&
              (attempts.first.containsKey('reviews') ||
                  attempts.first.containsKey('beforeReopen') ||
                  attempts.first.containsKey('rejected')))
            'firstPass':
                attempts.first['passed'] == true &&
                !attempts.first.containsKey('beforeReopen'),
        };
      }
      output['stage'] = name;
      output['elapsedMs'] = timer.elapsedMilliseconds;
      output['files'] = edits.files;
      output['report'] = store.checkpoint(run, output);
    }

    String? instance, device;
    var triedReopen = false;
    Future<FeatureJson> probe({
      bool prepare = false,
      bool reload = false,
      String? restartDevice,
    }) async {
      final reply = await request({
        'action': 'feature',
        if (prepare && implement) ...{
          'inspectScreen': true,
          'inspectOpening': true,
        },
        if (learning != 'off' || (!prepare && collectDesign())) 'learn': true,
        if (restartDevice != null) ...{
          'restart': true,
          'restartDevice': restartDevice,
        },
        'expectedInstance': ?instance,
        'expectedDevice': ?device,
        'plan': plan.data,
        if (reopen != null &&
            (prepare ||
                (reload && !triedReopen && reopen!.matches(edits.reloadHints))))
          'reopen': reopen!.data,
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
    Future<FeatureJson> restore() async {
      final conflicts = edits.rollback();
      final result = <String, dynamic>{
        'restored': conflicts.isEmpty,
        'conflicts': conflicts,
      };
      if (conflicts.isEmpty && (!skipRollbackReload || fleet != null)) {
        try {
          if (!sameSources(initial, sourceRevision(root))) {
            throw StateError('New external changes will not be loaded.');
          }
          if (fleet != null) {
            result.addAll(await fleet.reloadOriginal());
            return result;
          }
          final reloaded = await request({
            'action': 'call',
            'expectedInstance': instance,
            'expectedDevice': device,
            'tool': 'hot_reload',
            'arguments': <String, dynamic>{},
          });
          result['reloaded'] = reloaded['ok'] == true;
        } on Object {
          result['reloaded'] = false;
        }
      }
      return result;
    }

    store.begin(run);
    try {
      stage('context');
      var intelligence = await projectIntelligence(
        root,
        focus: plan.focus,
        designSpec: plan.visual['designSpec'],
      );
      final memory = store.memory(focus: plan.focus);
      final notes = (memory['notes'] as List)
          .where((n) => n['stale'] == false)
          .take(8)
          .toList();
      stage('prepare');
      final prepared = fleet == null
          ? await probe(prepare: true)
          : await fleet.prepare(
              plan,
              apply: apply,
              learning: learning,
              inspectScreen: implement,
              memory: design,
            );
      if (fleet != null) output['targets'] = prepared['targets'];
      if (prepared['ready'] != true) {
        throw StateError(prepared['reason'] ?? 'Readiness check failed.');
      }
      if (reopen != null && prepared['reopenSupported'] != true) {
        throw StateError(
          'Reopen unavailable. Restart the writer session with the updated CLI.',
        );
      }
      final restartDevice = prepared['restartDevice'];
      if (restart && (restartDevice is! String || restartDevice.isEmpty)) {
        throw StateError(
          'Restart not supported. Update the session worker and server.',
        );
      }
      instance = prepared['instance'] as String?;
      device = prepared['device'] as String?;
      if (fleet == null && (instance == null || device == null)) {
        throw StateError(
          'Missing app identity. Rebuild the server and restart the session.',
        );
      }
      final baseline = fleet != null || learning == 'off'
          ? null
          : LearnedDesign(
              prepared['samples'],
              enforce: learning == 'enforce',
              viewCount: (plan.visual['viewports'] as List?)?.length ?? 1,
              spec: plan.visual['designSpec'],
            );
      if (baseline != null) {
        design.deferTo(prepared['samples']);
        output['designBaseline'] = baseline.summary;
        if (fixStyle) {
          final properties = baseline.enforcedProperties;
          final missing = requireStyle.difference(properties.toSet());
          final keyboard = prepared['app']?['keyboard']?['height'];
          output['styleCoverage'] = {
            'properties': properties,
            if (keyboard is num && keyboard > 0) 'keyboardHeight': keyboard,
            if (missing.isNotEmpty) 'missing': missing.toList(),
          };
          if (missing.isNotEmpty) {
            throw StateError(
              'Missing repeated style evidence for ${missing.join(', ')}. Make the controls visible and check keyboard coverage before editing.',
            );
          }
        }
        if (baseline.enforce && baseline.unavailable != null) {
          throw StateError(baseline.unavailable!);
        }
      }
      if (fleet == null) output['app'] = prepared['app'];
      final patterns = selectedPatterns(plan.visual);
      if (patterns.isNotEmpty) output['designPatterns'] = patterns;
      final shared = repairMemory;
      if (shared != null) {
        try {
          final history = shared.recall(
            plan.checkpointSpec(plan.lastPhaseName),
            textFields: plan.exercisesTextFields,
          );
          if (history.isNotEmpty) output['repairHistory'] = history;
        } on Object {
          output['repairHistoryUnavailable'] = true;
        }
      }
      if (design.unavailable) output['designMemoryUnavailable'] = true;
      if (design.exists) output['designMemory'] = design.summary;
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
        if (design.active) 'designMemory': output['designMemory'],
        'repairHistory': ?output['repairHistory'],
        'performance': ?plan.data['performance'],
        if (fleet == null) ...{
          'app': prepared['app'],
          'references': prepared['references'],
        } else
          'targets': prepared['targets'],
        'knowledge': notes,
      };
      if (fleet == null) output['references'] = prepared['references'];
      final preparation = implement
          ? FeaturePreparation.build(
              root,
              plan,
              intelligence,
              app: prepared['app'],
              screenReview: prepared['screenReview'],
            )
          : null;
      if (preparation != null) output['preparation'] = preparation.advice;
      FeatureJson? layout;
      if (team?.reviewsLayout == true) {
        final reviews = <FeatureJson>[];
        output['layoutReviews'] = reviews;
        final base = {
          ...roleInput,
          'preparation': preparation!.advice,
          if (plan.exercisesTextFields) 'fieldGuidance': fieldGuidance,
          'context': preparation.context,
        };
        // One design revision is allowed. It consumes model time and tokens
        // but cannot write code or use an implementation repair slot.
        for (var round = 1; round <= 2; round++) {
          verifySources();
          stage('layout');
          final proposal = await team!.ask(root, 'layout', {
            ...base,
            if (reviews.isNotEmpty) ...{
              'previousLayout': layout,
              'feedback': reviews.last['findings'],
            },
          }, timeout);
          verifySources();
          stage('critique');
          final review = await team!.ask(root, 'critique', {
            ...base,
            'layout': proposal,
          }, timeout);
          verifySources();
          reviews.add(review);
          layout = proposal;
          if (review['passed'] == true) break;
          if (round == 2) {
            output['status'] = 'failed';
            throw StateError(
              'Layout rejected twice. See layoutReviews. No implementation attempted.',
            );
          }
        }
      }
      final originalContext = intelligence;
      final max = apply ? repairs : 0;
      FeatureJson? measured, candidate;
      List<FeatureJson>? rejected;
      for (var index = 0; index <= max + (compareRepairs ? 1 : 0); index++) {
        final confirm = index > max;
        verifySources();
        final change = index > 0 || implement;
        final attempt = <String, dynamic>{'number': index + 1, 'passed': false};
        final previous = compareRepairs ? attempts.firstOrNull : measured;
        List? proposalEdits;
        // At most once, immediately after the initial implementation. The
        // local proposal consumes a normal repair slot. Never stack retries.
        final drift = index == 1 ? candidate : null;
        final correction = drift == null ? null : edits.styleCorrection(drift);
        attempts.add(attempt);
        if (change) {
          stage(
            correction != null
                ? 'correctStyle'
                : confirm
                ? 'confirm'
                : index == 0
                ? 'implement'
                : 'repair',
          );
          if (correction != null) {
            proposalEdits = [correction];
            output['styleCorrection'] = attempt['styleCorrection'] = {
              'attempt': index + 1,
              for (final key in [
                'location',
                'property',
                'actual',
                'expected',
                'affected',
              ])
                key: drift![key],
              'remeasured': false,
            };
          } else if (confirm) {
            attempt['confirming'] = comparison!.bestIndex;
            proposalEdits = comparison.bestEdits!;
          } else {
            final proposal = await team!.ask(root, 'builder', {
              ...roleInput,
              if (plan.exercisesTextFields) 'fieldGuidance': fieldGuidance,
              if (preparation != null && index == 0)
                'preparation': preparation.advice,
              'approvedLayout': ?layout,
              'context': preparation != null && index == 0
                  ? preparation.context
                  : intelligence,
              'attempt': index + 1,
              'phase': index == 0 ? 'implement' : 'repair',
              if (previous != null) 'evidence': _agentEvidence(previous),
              if (rejected != null)
                'rejectedProposal': {
                  'issues': rejected,
                  'instructions':
                      'The last proposal was rejected before writing. Return a complete replacement against the current files. Locations refer to the rejected draft. Any live evidence is from the last applied version.',
                },
              if (comparison != null) ...{
                'candidate': index,
                'candidateCount': max,
                'priorCandidates': [...comparison.candidates],
              },
            }, timeout);
            proposalEdits = proposal['edits'];
          }
          try {
            attempt['edited'] = edits.apply(proposalEdits, current);
            if (edits.layoutHints.isNotEmpty)
              attempt['layoutHints'] = edits.layoutHints;
            if (edits.reloadHints.isNotEmpty)
              attempt['reloadHints'] = edits.reloadHints;
            rejected = null;
          } on ProposalRejected catch (error) {
            verifySources();
            rejected = error.issues;
            attempt['rejected'] = rejected;
            output['rejectedProposals'] = attempts
                .where((a) => a.containsKey('rejected'))
                .length;
            // No writes, reloads, action replays or reviews for this proposal.
            // Each replacement still consumes one authorized builder slot.
            if (comparison != null && !confirm) {
              comparison.candidates.add({
                'candidate': index,
                'eligible': false,
                'reason': error.reason,
                'blocking': [error.issues.first['kind']],
              });
              if (index < max || comparison.bestIndex != null) continue;
            } else if (index < max) {
              final signature = jsonEncode(error.issues);
              if (signatures.add(signature)) continue;
            }
            output['reason'] = error.reason;
            output['status'] = 'failed';
            break;
          }
          current = sourceRevision(root);
          intelligence = await projectIntelligence(
            root,
            focus: plan.focus,
            changes: edits.files,
            // A proposal cannot establish its own design conventions.
            initialConventions:
                originalContext['design']['conventions'] ?? const [],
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
        fits.clear();
        // If the worker exits during an action, do not trigger a second one.
        skipRollbackReload = true;
        final evidence = fleet == null
            ? <String, dynamic>{...await probe(reload: change)}
            : await fleet.verify(
                plan,
                reload: change,
                observe: collectDesign() ? observe : null,
              );
        if (evidence['recheck'] case final FeatureJson recheck) {
          final prior = evidence.remove('beforeReopen');
          final trigger = prior is FeatureJson
              ? reopenTrigger(plan, prior)
              : null;
          attempt['beforeReopen'] = prior;
          attempt['evidence'] = evidence;
          output['recheck'] = {...recheck, 'attempt': index + 1};
          if (reopen == null ||
              triedReopen ||
              !change ||
              !reopen!.matches(edits.reloadHints) ||
              prior is! FeatureJson ||
              prior['instance'] != instance ||
              prior['device'] != device ||
              trigger == null ||
              trigger['case'] != recheck['case'] ||
              trigger['failedStep'] != recheck['failedStep'] ||
              recheck['widgetType'] != reopen!.type ||
              (evidence['incomplete'] == false &&
                  (evidence['reopened'] != true ||
                      recheck['reopened'] != true ||
                      recheck['status'] !=
                          (evidence['passed'] == true
                              ? 'passed'
                              : 'failed')))) {
            throw StateError(
              'Unconfirmed reopen evidence. Inspect the app before retrying.',
            );
          }
          triedReopen = true;
        }
        if (fleet == null &&
            (evidence['instance'] != instance ||
                evidence['device'] != device)) {
          throw StateError(
            evidence['reason'] ?? 'The app changed during review.',
          );
        }
        if (fleet == null &&
            change &&
            reopen == null &&
            !restart &&
            edits.reloadHints.any((hint) => hint['hook'] == 'initState') &&
            reopenTrigger(plan, evidence) != null) {
          attempt['recheckAdvice'] =
              'An edited initState may not have run on the open screen. Reopen it safely and verify before rewriting. For disposable runs use --reopen FILE --repeat-cases.';
        }
        if (fleet == null) observe(sessionName, evidence);
        final restored =
            correction != null &&
            evidence['incomplete'] == false &&
            baseline!.restored(evidence['visual']?['samples'], drift!);
        if (correction != null)
          attempt['styleCorrection']['remeasured'] = restored;
        final difference = evidence['incomplete'] == false
            ? baseline?.compare(evidence)
            : null;
        skipRollbackReload = evidence['incomplete'] != false;
        attempt['evidence'] = evidence;
        verifySources();
        if (evidence['incomplete'] != false || evidence['passed'] is! bool) {
          output['reason'] = evidence['reason'] ?? 'Incomplete evidence.';
          break;
        }
        if (correction != null && !restored && evidence['passed'] == true) {
          output['status'] = 'failed';
          output['reason'] =
              'The original style and visible peer count could not be confirmed after correction.';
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
          observe(sessionName, fresh);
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
                    if (role == 'design') 'approvedLayout': ?layout,
                    'context': intelligence,
                    'attempt': index + 1,
                    'evidence': _agentEvidence(evidence),
                    'layoutHints': ?attempt['layoutHints'],
                    'quality': commands,
                  }, timeout)
                  .then((value) => MapEntry(role, value)),
          ]);
          reviews.addEntries(results);
          verifySources();
        }
        attempt['reviews'] = reviews;
        if (fixStyle &&
            index == 0 &&
            commands['passed'] == true &&
            reviews.values.every((r) => r['passed'] == true) &&
            evidence['cases']?['passed'] == true &&
            evidence['cases']['completed'] == evidence['cases']['total'] &&
            evidence['cases']['total'] == plan.phases.length &&
            evidence['errors'] is List &&
            (evidence['errors'] as List).isEmpty) {
          candidate = difference;
        }
        // Keep the first observation in the local report only. Reviewers
        // and the next builder get the compact recheck and current evidence.
        measured = attempt.containsKey('beforeReopen')
            ? (Map<String, dynamic>.of(attempt)..remove('beforeReopen'))
            : attempt;
        final passed =
            evidence['passed'] == true &&
            commands['passed'] == true &&
            reviews.values.every((r) => r['passed'] == true);
        attempt['passed'] = passed;
        if (comparison != null && (index != 0 || !passed)) {
          if (index == 0) {
            comparison.start(evidence);
            continue;
          }
          final eligible = comparison.consider(
            index,
            attempt,
            proposalEdits!,
            confirm: confirm,
            fits: fits,
          );
          if (confirm && !eligible) {
            output['status'] = 'failed';
            output['reason'] =
                'Selected repair did not pass fresh verification.';
            break;
          }
          if (!confirm) {
            if (index == max && comparison.bestIndex == null) {
              output['status'] = 'failed';
              output['reason'] =
                  'No repair passed all checks without increasing measured issues.';
              break;
            }
            // Never stack proposals. Restore both disk and the same live
            // app before another builder call or the final verification.
            stage('restore');
            final restored = await restore();
            attempt['rollback'] = restored;
            edits = drafts();
            if (restored['reloaded'] != true) {
              output['rollback'] = restored;
              output['reason'] =
                  'Could not restore the original app between repairs.';
              break;
            }
            current = initial;
            intelligence = originalContext;
            continue;
          }
        }
        if (shared != null &&
            previous != null &&
            proposalEdits != null &&
            correction == null) {
          try {
            final prior = _targetEvidence(previous['evidence']);
            final signals = <String>{
              for (final target in _targetEvidence(evidence).entries)
                ...shared.outcomes(
                  prior[target.key]!,
                  target.value,
                  proposalEdits,
                  passed: passed,
                ),
            };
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
    } on EditMismatch catch (e) {
      output['reason'] = e.message;
    } on FormatException {
      output['reason'] =
          'Invalid agent edits, reviewer reply or app evidence. Inspect the current step.';
    } on Object {
      output['reason'] =
          'The operation could not be confirmed. Check session status, adapter and app state.';
    } finally {
      if (output['status'] != 'passed' && edits.files.isNotEmpty) {
        output['rollback'] = await restore();
        if (output['rollback']['reloaded'] != true) {
          output['status'] = 'incomplete';
        }
      }
    }
    output['passed'] = output['status'] == 'passed';
    if (designId != null && output['passed'] == true) {
      // Optional persistence can never turn a verified action into a replay.
      try {
        verifySources();
        output['savedDesign'] = {
          'saved': true,
          ...designs.save(
            designId,
            finalSamples,
            scope: designScope,
            views: (plan.visual['viewports'] as List?)?.length ?? 1,
          ),
        };
      } on Object catch (e) {
        output['savedDesign'] = {
          'id': designId,
          'saved': false,
          'reason': e is StateError
              ? e.message
              : 'Could not save the reference. Check style coverage and source files.',
        };
      }
    }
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
