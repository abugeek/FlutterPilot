part of '../fp_server.dart';

Future<int> runExplore(
  Directory root, {
  required int workers,
  required int seconds,
  required int seed,
  String? scenario,
  bool saveFlows = false,
  bool changed = false,
}) async {
  root = root.absolute;
  if (workers < 1 || workers > 3 || seconds < 1) {
    throw const FormatException('Invalid workers or budget.');
  }
  final command = launchCommandFor(root, device: headless).command;
  if (command.first != headlessFlag) {
    throw const FormatException(
      'Explore requires a plain headless debug launch.',
    );
  }
  final init = HeadlessFlow.seedFor(root, scenario);
  final build = HeadlessBuild(root, command[1], command.sublist(2));
  final snapshot = File(
    headlessEntrypointFile(root),
  ).parent.createTempSync('explore-');
  final timer = Stopwatch()..start();
  try {
    stdout.writeln(
      'Headless only. SDK HTTP mocked, unmatched requests blocked; raw sockets and other isolates are outside this guard.',
    );
    final inputs = GuardInputs(root, headlessPackageConfig(root));
    final impact = FlowImpact(inputs);
    final reference = changed ? impact.reference(snapshot) : null;
    if (changed && impact.changed.isEmpty) {
      // No guard history in a fresh checkout. Git is a priority hint only.
      try {
        final diff = await Process.run('git', [
          'diff',
          '--name-only',
          '--relative',
          'HEAD',
          '--',
          'lib',
        ], workingDirectory: root.path);
        if (diff.exitCode == 0) {
          impact.changed.addAll(
            const LineSplitter().convert(diff.stdout as String),
          );
        }
      } on ProcessException {
        // Not a Git checkout or Git unavailable. Use creation sites only.
      }
    }
    if (await build.assemble(stdout, snapshot: snapshot) != 0) return 2;
    stdout.writeln(
      'Build ${timer.elapsedMilliseconds}ms. $workers workers, seed $seed, ${seconds}s.',
    );
    final after = GuardInputs(root, headlessPackageConfig(root));
    if (after.rebuild(inputs) ||
        after.changed(inputs).isNotEmpty ||
        after.fixturesChanged(inputs)) {
      throw StateError(
        'Inputs changed during the build. Run fp explore again.',
      );
    }
    if (changed) {
      stdout.writeln('Edited files: ${impact.changed.take(8).join(", ")}');
      if (reference == null) {
        stdout.writeln(
          'No comparable earlier build. Findings have unknown origin. Run fp check --all or fp explore before editing for a baseline.',
        );
      }
    } else {
      impact.rememberBuild(File('${snapshot.path}/kernel_blob.bin'));
    }
    return await _search(
      build,
      snapshot,
      init,
      scenario,
      workers,
      seed,
      seconds,
      saveFlows,
      changed ? impact : null,
      reference,
    );
  } finally {
    await build.close();
    snapshot.deleteSync(recursive: true);
  }
}

/// Each path starts over. Workers share neither an app nor a back stack.
class _Frontier {
  _Frontier(int seed, this.edits) : random = Random(seed);
  final Set<String> edits;

  final Random random;
  final states = <String>{}, routes = <String>{}, tried = <String>{};
  final controls = <String, String>{};
  final queues = List.generate(5, (_) => Queue<(_Path, String?)>());
  final queued = <String>{};
  // A saved path can finish before its parent screen is catalogued.
  final seeded = <String, String?>{};
  int get pending => queues.fold(0, (n, q) => n + q.length);
  (_Path, String?) take() =>
      queues.firstWhere((q) => q.isNotEmpty).removeFirst();

  void expand(Map screen, _Path path) {
    final route = crawlRoute(screen['route'] as String);
    routes.add(route);
    final elements = (screen['controls'] as List).cast<Map>();
    final fresh = states.add(explorationState(screen));
    final counts = <String, int>{};
    final inputs = <_Step>[];
    final buttons = <(_Step, String)>[];
    final actions = <(int, _Path, String?)>[];
    void offer(int priority, _Path steps, [String? id]) {
      final next = [...path, ...steps];
      if (steps.length == 1 &&
          steps.first['tool'] == 'set_app_settings' &&
          path.any((s) => jsonEncode(s) == jsonEncode(steps.first))) {
        return;
      }
      if (next.length > 7) return;
      final key = jsonEncode(next);
      if (id != null && seeded.containsKey(key)) seeded[key] = id;
      if (queued.add(key)) {
        final direct = id != null && edits.any((file) => id.contains('$file:'));
        actions.add((direct && priority <= 1 ? 0 : priority + 1, next, id));
      }
    }

    final back = _step('press_key', {'key': 'back'});
    final enter = _step('press_key', {'key': 'enter'});
    final scale = _step('set_app_settings', {'textScale': 2});
    final rotate = _step('set_app_settings', {'windowSize': '844x390'});
    final scrolled = path.isNotEmpty && path.last['tool'] == 'scroll_into_view';
    if (fresh) {
      for (final g in (screen['gestures'] as List? ?? []).whereType<Map>()) {
        final key = g['key'];
        if (key is! String ||
            !stableLabel(key) ||
            !const {'left', 'right', 'up', 'down'}.contains(g['direction'])) {
          continue;
        }
        offer(0, [
          _step('gesture_widget', {
            'key': key,
            'gesture': 'swipe',
            'direction': g['direction'],
          }),
        ]);
      }
      offer(path.isEmpty || '${screen["shape"]}'.contains('Row@') ? 0 : 2, [
        scale,
      ]);
      offer(path.isEmpty ? 1 : 3, [rotate]);
      if (screen['depth'] > 1 &&
          !elements.any((c) => c['type'] == 'BackButton')) {
        offer(elements.isEmpty ? 0 : 2, [back]);
      }
      if (screen['scroll'] == true && !scrolled) {
        for (final fraction in [1, .5]) {
          offer(1, [
            _step('scroll_into_view', {'fraction': fraction}),
          ]);
        }
      }
    }
    for (final c in elements) {
      final type = c['type'] as String;
      final index = counts.update(type, (n) => n + 1, ifAbsent: () => 0);
      final field =
          type.endsWith('TextField') ||
          type == 'TextFormField' ||
          type == 'EditableText';
      final label = '${c["key"] ?? c["text"] ?? ""}';
      final selector =
          c['key'] ?? (field || label.isEmpty ? '$type[index=$index]' : label);
      final choice = c['key'] ?? (field || label.isEmpty ? index : label);
      final id = '$route:$type:${c["source"]}:$choice';
      final newControl = !controls.containsKey(id);
      controls[id] = _brief('$route $type ${field ? selector : label}');
      if (!newControl &&
          (field ||
              !fresh ||
              scrolled ||
              path.lastOrNull?['tool'] == 'set_app_settings')) {
        continue;
      }
      if (Redaction.text(selector) != selector || selector.length > 160) {
        continue;
      }
      if (field) {
        final example = plausibleText(label);
        _Step edit(String value) =>
            _step('enter_text', {'key': selector, 'text': value});
        inputs.add(edit(example));
        for (final value in [example, '🚀', 'مرحبا', 'x' * 1024, '']) {
          offer(fieldPriority(value, example, submit: false), [
            edit(value),
          ], id);
          offer(fieldPriority(value, example, submit: true), [
            edit(value),
            enter,
          ], id);
        }
        offer(2, [edit(example), edit('')], id);
        continue;
      }
      if (type == 'BackButton') {
        offer(2, [back], id);
        continue;
      }
      final tap = _step('tap_widget', {'key': selector});
      if (newControl && type.endsWith('Button') && type != 'IconButton') {
        buttons.add((tap, id));
      }
      offer(
        !newControl
            ? 3
            : c['navigation'] == true ||
                  type.endsWith('Button') ||
                  c['state'] != null
            ? 0
            : 1,
        [tap],
        id,
      );
      if (path.isEmpty) {
        for (final condition in ['offline', 'slow_3g']) {
          offer(index == 0 && c['navigation'] == true ? 1 : 3, [
            _step('simulate_network', {'condition': condition}),
            tap,
          ], id);
        }
      }
    }
    // Submit realistic combinations as well as single-field boundary
    // probes. A validator can keep a button disabled until all are filled.
    if (inputs.isNotEmpty) {
      for (final (tap, id) in buttons) {
        offer(0, [...inputs, tap], id);
      }
    }
    actions.shuffle(random);
    for (final (priority, steps, id) in actions) {
      queues[priority].add((steps, id));
    }
  }
}

String _describe(_Path steps) => steps.isEmpty
    ? 'Start app'
    : steps
          .map((raw) {
            final step = chainStep(raw)!;
            final args = step.arguments.entries.map((e) {
              final v = e.value;
              final value = v is String && v.length > 160
                  ? '${v.length} × "x"'
                  : jsonEncode(v);
              return '${e.key}: $value';
            });
            return '${step.tool}(${args.join(", ")})';
          })
          .join(' → ');

class _Confirmed {
  _Confirmed(this.issue, this.steps, this.png, this.ms);
  final _Issue issue;
  final _Path steps;
  final String png;
  final int ms;
}

Future<int> _search(
  HeadlessBuild build,
  Directory snapshot,
  Map<String, dynamic> init,
  String? scenario,
  int workers,
  int seed,
  int seconds,
  bool saveFlows,
  FlowImpact? impact,
  File? reference,
) async {
  final timer = Stopwatch()..start();
  Duration left() => Duration(seconds: seconds) - timer.elapsed;
  bool available() => !build.cancelled && left().inMilliseconds > 400;
  // On a busy machine the search left no time to replay a single journey
  // three times. Saving gets half as long again, until there are five.
  Duration verifyLeft() => left() + Duration(seconds: seconds ~/ 2);
  final frontier = _Frontier(seed, impact?.changed ?? const {});
  final comparisons = <String, String>{};
  final journeys = saveFlows ? _Journeys() : null;
  final shapes = <String>{};
  final probeSeed = {...init, 'exploreTemplate': true};
  final explored = <String, Set<String>>{};
  final attempted = <String>{};
  final found = <_Confirmed>[];
  String? firstIncomplete;
  var blocked = 0, failed = 0, runs = 0;
  final attempts = <String>[];
  void onUnmocked(String marker) {
    shapes.addAll(requestShapes(marker));
    blocked++;
  }

  Future<_Observation> run(_Path path, {bool capture = false}) async {
    final number = ++runs;
    final watch = Stopwatch()..start();
    final r = await _Probe(
      _FlowRun(build, snapshot),
      probeSeed,
      path,
      capture: capture,
    ).run(left());
    attempts.add(
      '#$number ${watch.elapsedMilliseconds}ms ${_describe(path)} '
      '${r.unmocked ? "blocked" : r.error ?? r.issues.keys.join(", ")}',
    );
    if (r.marker case final marker?) onUnmocked(marker);
    if (r.error != null || r.unmocked) {
      r.issues.clear();
      if (r.error != null &&
          !r.error!.contains('Widget not found') &&
          !r.error!.contains('is disabled and cannot be tapped')) {
        failed++;
        firstIncomplete ??= '${_describe(path)} — ${r.error}';
      }
    }
    return r;
  }

  final checks = Queue<Future<void> Function()>();

  // Share the same worker limit and deadline. Keep the full path for
  // comparison: a reduced path can exercise different pre-edit code.
  void compare(String id, _Path path) {
    var clean = 0;
    for (var i = 0; i < 2; i++) {
      checks.add(() async {
        final old = await _Probe(
          _FlowRun(build, snapshot)..reference = reference,
          probeSeed,
          path,
        ).run(left());
        runs++;
        final outcome = old.unmocked
            ? 'blocked'
            : old.error ??
                  (old.screen == null
                      ? 'incomplete'
                      : old.issues.isEmpty
                      ? 'clean'
                      : old.issues.keys.join(', '));
        attempts.add('Reference ${_describe(path)}: $outcome');
        if (old.error != null || old.unmocked || old.screen == null) return;
        if (old.issues.isNotEmpty) {
          // A source line shift or a different message can be the old defect.
          comparisons[id] = 'Earlier build also failed on this path';
        } else if (++clean == 2) {
          comparisons[id] =
              'Observed only after edits on this path (2 clean reference replays)';
        }
      });
    }
  }

  Future<void> confirm(String id, _Path path) async {
    // Exhaustive for short cases. A seven-step path has 127 proper
    // subsequences: on longer paths try dropping one step at a time.
    if (impact == null) {
      for (final subset in reductionCandidates(path)) {
        if (!available()) return;
        final key = jsonEncode(subset);
        final issues = explored[key] ??= (await run(
          subset,
        )).issues.keys.toSet();
        if (issues.contains(id)) {
          path = subset;
          break;
        }
      }
    }
    for (var i = 0; i < 2; i++) {
      if (!available()) return;
      final r = await run(path, capture: i == 1);
      final issue = r.issues[id];
      if (issue == null) return;
      if (i == 1 && r.image != null) {
        found.add(_Confirmed(issue, path, r.image!, timer.elapsedMilliseconds));
      }
    }
  }

  Future<void> visit(_Path path, String? control) async {
    final r = await run(path);
    explored[jsonEncode(path)] = r.issues.keys.toSet();
    if (r.error != null || r.unmocked) {
      frontier.seeded.remove(jsonEncode(path));
      return;
    }
    journeys?.consider(path, r);
    if (control != null) frontier.tried.add(control);
    if (r.screen case final screen?) frontier.expand(screen, path);
    for (final id in r.issues.keys) {
      if (!attempted.add(id)) continue;
      checks.add(() => confirm(id, path));
      final issue = r.issues[id]!;
      if (reference != null &&
          (issue.kind == _Kind.exception || issue.kind == _Kind.overflow)) {
        compare(id, path);
      }
    }
  }

  frontier.queues.first.add(([], null));
  if (impact != null) {
    for (final path in _affectedPaths(build.root, impact, init)) {
      final key = jsonEncode(path);
      if (frontier.queued.add(key)) {
        frontier.seeded[key] = null;
        frontier.queues.first.add((path, null));
      }
    }
    stdout.writeln('Prioritized ${frontier.queued.length} saved paths.');
  }
  await drainSearch(workers, () {
    if (available() && checks.isNotEmpty) {
      return checks.removeFirst();
    }
    // Share both worker slots and the deadline with failure discovery.
    if (journeys != null &&
        !build.cancelled &&
        verifyLeft().inSeconds >= 4 &&
        (available() || journeys.saved.length < 5) &&
        (frontier.queues.take(2).every((q) => q.isEmpty) ||
            left().inSeconds <= seconds ~/ 3)) {
      final steps = journeys.take();
      if (steps != null) {
        return () async {
          final file = await _verifyJourney(
            build,
            snapshot,
            steps,
            scenario,
            verifyLeft,
            attempts.add,
            () => ++journeys.replayCount,
            onUnmocked,
          );
          if (file != null) journeys.saved.add(file);
        };
      }
    }
    if (!available() || frontier.pending == 0) return null;
    final (path, control) = frontier.take();
    return () => visit(path, control);
  });
  found.sort((a, b) {
    final severity = a.issue.kind.index.compareTo(b.issue.kind.index);
    return severity != 0 ? severity : a.issue.id.compareTo(b.issue.id);
  });
  final root = build.root;
  final reportFile = newProjectFile(
    root.path,
    'flutterpilot/reports/${path_pkg.basename(snapshot.path)}/report.txt',
  );
  final report = reportFile.parent..createSync(recursive: true);
  for (final path in frontier.seeded.entries) {
    if (explored.containsKey(path.key) && path.value != null) {
      frontier.tried.add(path.value!);
    }
  }
  final missed = [
    for (final e in frontier.controls.entries)
      if (!frontier.tried.contains(e.key)) e.value,
  ];
  final summary = StringBuffer()
    ..writeln(
      '${found.length} reproduced twice in ${timer.elapsedMilliseconds}ms ($runs fresh apps). '
      '${frontier.routes.length} route patterns, ${frontier.states.length} states, ${frontier.tried.length}/${frontier.controls.length} observed controls tried.',
    )
    ..writeln('Routes: ${frontier.routes.take(15).join(", ")}')
    ..writeln(
      'Untried (${missed.length}): ${missed.take(6).join(", ")}${missed.length > 6 ? "…" : ""}',
    )
    ..writeln(
      'Pending paths: ${frontier.pending}. Unconfirmed: ${attempted.length - found.length}. '
      'Blocked HTTP: $blocked runs. Incomplete attempts: $failed.',
    );
  if (firstIncomplete != null) {
    summary.writeln('First incomplete: $firstIncomplete');
  }
  if (blocked > 0) _mockTemplate(report, shapes, summary);
  if (journeys != null) {
    summary.writeln(
      'Verified ${journeys.saved.length} of ${journeys.attempted.length} attempted journeys '
      '(3 fresh passes required, ${journeys.replayCount} validation runs).',
    );
    for (final file in journeys.saved) {
      summary.writeln('   fp flows $file');
    }
    if (journeys.saved.isEmpty) {
      summary.writeln(
        'No verified journeys. Check mocks, visible stable content, budget and fp_sdk version.',
      );
    }
  }
  for (final (i, f) in found.indexed) {
    final flow = {
      'scenario': ?scenario,
      'steps': [
        ...f.steps,
        _step('assert_recovered', {'kind': f.issue.kind.name}),
      ],
    };
    final shot = newProjectFile(root.path, '${report.path}/${i + 1}.png')
      ..createSync(exclusive: true)
      ..writeAsBytesSync(base64Decode(f.png));
    final name =
        'explore-${f.issue.kind.name}-${f.issue.location.replaceAll(RegExp(r"[^a-zA-Z0-9]"), "-")}';
    final file = _writeCase(
      root,
      name,
      const JsonEncoder.withIndent('  ').convert(flow),
    );
    summary
      ..writeln('${i + 1}. ${f.issue} (${f.ms}ms)')
      ..write(
        impact == null
            ? ''
            : '   ${comparisons[f.issue.id] ?? "Origin unknown, comparison incomplete"}.\n',
      )
      ..writeln('   ${_describe(f.steps)}')
      ..writeln(
        '   ${path_pkg.relative(shot.path, from: root.path)} · fp flows ${path_pkg.relative(file.path, from: root.path)}',
      );
  }
  reportFile.createSync(exclusive: true);
  reportFile.writeAsStringSync(
    'Seed $seed, workers $workers, budget ${seconds}s, scenario ${scenario ?? "none"}. SDK HTTP mocked or blocked.\n'
    '$summary\nControls:\n${frontier.controls.entries.map((e) => "${frontier.tried.contains(e.key) ? "tried" : "missed"} ${e.value}").join("\n")}\nAttempts:\n${attempts.join("\n")}',
  );
  stdout.write(summary);
  stdout.writeln(
    'Report: ${path_pkg.relative(report.path, from: root.path)}/report.txt',
  );
  if (found.isNotEmpty) return 1;
  return build.cancelled ||
          frontier.states.isEmpty ||
          journeys?.saved.isEmpty == true ||
          failed > 0 ||
          blocked > 0 ||
          attempted.isNotEmpty
      ? 2
      : 0;
}

/// Use matching flows only for navigation. Never dispatch arbitrary steps,
/// copy a fixture into another scenario or replay a partial transaction.
Iterable<_Path> _affectedPaths(
  Directory root,
  FlowImpact impact,
  Map init,
) sync* {
  for (final file in impact.inputs.scenarios.keys) {
    if (path_pkg.basename(path_pkg.dirname(file)) != 'flows') continue;
    final hits = impact.hits[path_pkg.basename(file)];
    if (hits == null || !hits.any(impact.changed.contains)) continue;
    try {
      final flow = HeadlessFlow.read(root, File(file));
      if (jsonEncode(Map.of(flow.seed)..remove('clock')) != jsonEncode(init)) {
        continue;
      }
      final path = <_Step>[];
      for (final raw in flow.steps) {
        final step = chainStep(raw)!;
        if (step.tool == 'assert_widget' ||
            step.tool == 'wait_for' ||
            step.tool == 'assert_recovered') {
          continue;
        }
        _extension(step);
        path.add(_step(step.tool, step.arguments));
      }
      if (path.isNotEmpty && path.length <= 7) yield path;
    } catch (_) {
      // Unsupported actions do not become exploration seeds.
    }
  }
}
