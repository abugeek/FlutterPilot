part of '../fp_server.dart';

/// Same input as a session plan, optionally with a scenario and UTC clock.
/// Reject unsupported state instead of silently running against an empty DB.
class HeadlessFlow {
  HeadlessFlow(
    this.name,
    this.steps,
    this.seed,
    this.windowSize,
    this._source,
    this._path,
  );
  final String windowSize;
  final String _path;
  final String _source;

  String changeId(int step, String text) {
    final hash = sha256.convert(utf8.encode(jsonEncode([_source, step, text])));
    return '${path_pkg.basenameWithoutExtension(name)}:$step:${hash.toString().substring(0, 16)}';
  }

  String location(int step) {
    final tools = RegExp(r'"tool"\s*:').allMatches(_source).toList();
    if (tools.length != steps.length || step < 1 || step > steps.length) {
      return name;
    }
    final line =
        '\n'.allMatches(_source.substring(0, tools[step - 1].start)).length + 1;
    return '$_path:$line';
  }

  /// Cheap ordering hint only. Missing or generated strings never exclude
  /// a flow. Avoid single-character substrings and ubiquitous route slashes.
  int priority(Set<String> failed, String edited) {
    if (failed.contains(name)) return 0;
    if (edited.isNotEmpty) {
      for (final raw in steps) {
        final step = chainStep(raw);
        if (step == null || step.tool == 'press_key') continue;
        final a = step.arguments;
        for (final value in [
          a['key'],
          if (step.tool != 'enter_text') a['text'],
          a['route'],
        ]) {
          if (value is String &&
              value.length >= 3 &&
              (edited.contains("'$value'") || edited.contains('"$value"'))) {
            return 1;
          }
        }
      }
    }
    return 2;
  }

  final String name;
  final List steps;
  final Map<String, dynamic> seed;

  factory HeadlessFlow.read(Directory root, File file) {
    return HeadlessFlow.parse(root, file, file.readAsStringSync());
  }

  factory HeadlessFlow.parse(Directory root, File file, String source) {
    final raw = jsonDecode(source);
    final plan = raw is List ? {'steps': raw} : raw as Map;
    final steps = plan['steps'];
    if (plan.keys.any(
          (k) =>
              !const {'steps', 'scenario', 'clock', 'windowSize'}.contains(k),
        ) ||
        steps is! List ||
        steps.isEmpty) {
      throw const FormatException(
        'Expected non-empty steps and optional scenario, clock, windowSize.',
      );
    }
    final size = plan.containsKey('windowSize')
        ? parseWindowSize('${plan["windowSize"]}')
        : headlessDefaultSize;
    if (size == null ||
        size.width < 1 ||
        size.height < 1 ||
        size.width > 4096 ||
        size.height > 4096) {
      throw const FormatException(
        'Use windowSize like "390x844" (up to 4096 per side).',
      );
    }
    final explore = chainStep(steps.last)?.tool == 'assert_recovered';
    if (explore) {
      _validateProbe(steps);
    } else if (!steps.any((s) => s is Map && s['tool'] == 'assert_widget')) {
      throw const FormatException(
        'Include an assert_widget to verify the result.',
      );
    }
    return HeadlessFlow(
      path_pkg.basename(file.path),
      steps,
      seedFor(root, plan['scenario'], plan['clock']),
      '${size.width}x${size.height}',
      source,
      path_pkg.relative(file.absolute.path, from: root.absolute.path),
    );
  }

  static Map<String, dynamic> seedFor(
    Directory root,
    Object? name, [
    Object? clock,
  ]) {
    if (clock != null &&
        (clock is! String ||
            !clock.endsWith('Z') ||
            DateTime.tryParse(clock) == null)) {
      throw const FormatException(
        'Use a UTC clock such as 2026-01-01T12:00:00Z.',
      );
    }
    final seed = <String, dynamic>{'clock': ?clock};
    if (name != null) {
      if (name is! String || !RegExp(r'^[a-z0-9_-]+$').hasMatch(name)) {
        throw const FormatException('Invalid scenario name.');
      }
      final input = File('${root.path}/flutterpilot/scenarios/$name.json');
      final data = jsonDecode(input.readAsStringSync()) as Map<String, dynamic>;
      final scenario = Scenario.fromJson(data);
      if (data.keys.any(
            (k) => !const {
              'description',
              'mocks',
              'channelMocks',
              'route',
            }.contains(k),
          ) ||
          (scenario.route != null && scenario.route != '/')) {
        throw FormatException(
          '$name: use a mocks-only scenario and navigate in steps.',
        );
      }
      if (scenario.mocks.length != (data['mocks'] as List? ?? []).length ||
          scenario.channelMocks.length !=
              (data['channelMocks'] as List? ?? []).length ||
          scenario.mocks.any(
            (m) =>
                m['urlPattern'] is! String ||
                (m['urlPattern'] as String).isEmpty ||
                m.keys.any(
                  (k) => !const {
                    'urlPattern',
                    'statusCode',
                    'delayMs',
                    'body',
                    'error',
                  }.contains(k),
                ) ||
                (m['statusCode'] != null && m['statusCode'] is! int) ||
                (m['delayMs'] != null && m['delayMs'] is! int) ||
                !const {null, 'timeout', 'connection'}.contains(m['error']) ||
                (m['body'] != null && m['body'] is! String),
          ) ||
          scenario.channelMocks.any(
            (m) =>
                m['channel'] is! String ||
                (m['channel'] as String).isEmpty ||
                m.keys.any(
                  (k) => !const {
                    'channel',
                    'method',
                    'result',
                    'errorCode',
                    'errorMessage',
                  }.contains(k),
                ),
          )) {
        throw FormatException(
          '$name: malformed mocks. Check HTTP and channel fields in the scenario.',
        );
      }
      seed['httpMocks'] = scenario.mocks;
      seed['channelMocks'] = scenario.channelMocks;
    }
    return seed;
  }
}

String _brief(Object? value) {
  final line = Redaction.text('$value').replaceAll(RegExp(r'\s+'), ' ');
  return line.length <= 240 ? line : '${line.substring(0, 240)}…';
}

/// The first Riverpod `AsyncError` in the text of get_state, with the place
/// that threw it.
String? caughtStateError(String state) {
  final match = RegExp(
    r'AsyncError<.*?>\(error: (.*?), stackTrace: ([^)]*\))?',
    dotAll: true,
  ).firstMatch(state);
  if (match == null) return null;
  final at = RegExp(
    r'\((package:[^)]+:\d+)\)',
  ).firstMatch(match[2] ?? '')?.group(1);
  return '${match[1]}${at == null ? "" : " at $at"}';
}

Map<String, String> _flowEnvironment(Directory root, Directory data) => {
  ...headlessEnvironment(root, path_pkg.basename(data.path)),
  'FLUTTERPILOT_FLOW': path_pkg.join(data.path, 'flow.json'),
  'HOME': data.path,
  if (Platform.isWindows) 'USERPROFILE': data.path,
  for (final key in ['TMPDIR', 'TMP', 'TEMP'])
    key: path_pkg.join(data.path, 'tmp'),
};

/// One private app per attempt. A warm worker waits at the restart gate
/// while the previous attempt's data is deleted.
class _FlowRun {
  _FlowRun(this.build, this.snapshot, [this.warm]);
  final HeadlessBuild build;
  final Directory snapshot;
  final _GuardShell? warm;
  File? reference;
  late final data = warm?.data ?? snapshot.parent.createTempSync('flow-');
  late final shell =
      warm ??
      HeadlessShell(
        build,
        snapshot.path,
        reference?.path ?? path_pkg.join(snapshot.path, 'kernel_blob.bin'),
        _flowEnvironment(build.root, data),
      );
  late final server = FlutterPilotServer(
    projectRoot: build.root,
    callLog: false,
    staticTools: true,
  ).._flow = shell;
  late final missed = File('${data.path}/flow.json.unmocked');
  int? ready;

  Future<CallToolResult> call(
    String name, [
    Map<String, dynamic> args = const {},
  ]) => Future.sync(
    () => server._toolCallbacks[name]!(args, FlutterPilotServer._localExtra),
  );

  Future<void> start(Map seed, String size) async {
    File(
      '${data.path}/flow.json',
    ).writeAsStringSync(jsonEncode({...seed, 'windowSize': size}));
    final launch = await call('launch_app', {'device': headless});
    if (launch.isError) throw StateError('Headless launch failed.');
    await server._resizeFlow(size);
    ready = shell.timer.elapsedMilliseconds;
  }

  /// Read the HTTP marker *after* the app has stopped making requests.
  Future<String?> close({required bool passed}) async {
    try {
      if (passed && warm != null && !warm!.retire) {
        try {
          await warm!
              .park(server._vmService!)
              .timeout(const Duration(seconds: 5));
        } on TimeoutException {
          // The replay already finished. If parking under load is slow,
          // require a full process exit instead, just like a retiring worker.
          warm!.discard = true;
          await shell.stop();
          warm!.mark('retired after restart timeout');
        } catch (_) {
          await shell.stop();
          rethrow;
        }
      } else {
        await shell.stop();
      }
      return missed.existsSync() ? _brief(missed.readAsStringSync()) : null;
    } finally {
      try {
        await server.stop();
      } finally {
        data.deleteSync(recursive: true);
      }
    }
  }
}

extension on _FlutterPilotServerBase {
  Future<void> _resizeFlow(String size) async {
    final result = await _callExtensionRaw('ext.flutterpilot.crawlScreen', {
      'size': size,
    });
    if (result.isError || result.data?['windowSize'] != size) {
      throw StateError('Cannot verify $size layout. Update fp_sdk.');
    }
  }
}

File _flowScreenshot(Directory root, String report, int index, String png) =>
    newProjectFile(root.path, 'flutterpilot/reports/$report/$index.png')
      ..createSync(recursive: true, exclusive: true)
      ..writeAsBytesSync(base64Decode(png));

Future<bool> _runFlow(
  HeadlessBuild build,
  Directory snapshot,
  HeadlessFlow flow,
  int index,
  String? reportName,
  void Function(String) emit,
  _GuardShell? warm,
  FlowFailures batch, {
  FlowImpact? impact,
  void Function(String)? onUnmocked,
}) async {
  final run = _FlowRun(build, snapshot, warm);
  if (chainStep(flow.steps.last)?.tool == 'assert_recovered') {
    return _replayProbe(run, flow, index, reportName!, emit);
  }
  final call = run.call;
  final server = run.server;
  final shell = run.shell;
  final failures = <String>[];
  String? cause;
  String? kind, caught;
  Map? error;
  int? failedStep;
  var completed = false;
  try {
    await run
        .start(flow.seed, flow.windowSize)
        .timeout(const Duration(seconds: 60));
    final chain = await call('execute_action_chain', {'steps': flow.steps});
    warm?.mark('chain');
    final verdict = chain.structuredContent;
    if (chain.isError == true ||
        verdict?['passed'] != true ||
        verdict?['completedSteps'] != flow.steps.length ||
        verdict?['totalSteps'] != flow.steps.length) {
      final step = verdict?['failedStep'];
      kind = assertionFailureKind(verdict?['failureKind']);
      if (step is int) failedStep = step;
      final tool = step is int && step > 0 && step <= flow.steps.length
          ? chainStep(flow.steps[step - 1])?.tool
          : null;
      final expected = tool == 'assert_widget'
          ? chainStep(flow.steps[(step as int) - 1])?.arguments['text']
          : null;
      final reason =
          verdict?['failureReason'] ??
          chain.content.whereType<TextContent>().firstOrNull?.text ??
          'Incomplete action chain';
      failures.add(
        '${step == null ? "chain" : "step $step ${tool ?? ""}"}: ${_brief(reason)}${expected == null ? "" : " Expected ${_brief(expected)}."}',
      );
      if (reportName != null &&
          tool == 'assert_widget' &&
          kind == 'textNotVisible' &&
          step is int &&
          expected is String) {
        try {
          final screen = await server._callExtensionRaw(
            'ext.flutterpilot.crawlScreen',
            {'explore': 'true'},
          );
          final tip = flowChangeHint(build.root, flow, step, screen.data);
          if (tip != null) failures.add(tip);
        } catch (_) {
          // Optional evidence must not mask the original failure.
        }
      }
    }
    if (reportName == null &&
        failures.isEmpty &&
        flow.steps.any((s) => chainStep(s)?.tool == 'enter_text') &&
        verdict?['recordableText'] != true) {
      failures.add('Replay did not approve every input field.');
    }
    completed = failures.isEmpty;
    if (completed) batch.reached(flow);
    // There is no next tool call on a disposable VM to report late
    // failures. Cover the SDK's quiet window even for read-only chains.
    if (completed) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  } catch (e) {
    failures.add(_brief(e));
  }
  try {
    if (server._vmService != null) {
      final errors = await call('get_errors');
      final report = errors.structuredContent;
      if (errors.isError == true ||
          report?['status'] == 'unavailable' ||
          report?['hasErrors'] != false) {
        final first = (report?['errors'] as List?)?.firstOrNull;
        if (first is Map) error = first;
        if (first is Map &&
            first['location'] != null &&
            (completed ||
                failures.singleOrNull?.contains(
                      'App error detected by this step',
                    ) ==
                    true ||
                failures.singleOrNull?.contains(
                      'Stopped waiting after the app threw',
                    ) ==
                    true)) {
          cause = '${first["message"]} ${first["location"]}';
        }
        failures.add(
          first is Map
              ? '${_brief(first["message"])} ${first["location"] ?? ""}'
              : _brief(
                  errors.content.whereType<TextContent>().firstOrNull?.text ??
                      'Cannot read errors',
                ),
        );
      }
    } else if (failures.isEmpty) {
      failures.add('Lost connection before reading errors.');
    }
  } catch (e) {
    failures.add(_brief(e));
  }
  if (failures.isNotEmpty && server._vmService != null) {
    // The usual reason a screen stays empty: the app caught the error and
    // shows its own message, so nothing was thrown for get_errors to report.
    try {
      final state = await call('get_state');
      caught = caughtStateError(
        state.content.whereType<TextContent>().map((c) => c.text).join('\n'),
      );
      if (caught != null) {
        if (failures.length == 1 &&
            failures.single.contains('Stopped waiting after Riverpod error')) {
          cause = caught;
        }
        failures.add('App state holds ${_brief(caught)}');
      }
    } catch (_) {
      // No state plugin.
    }
  }
  if (failures.isNotEmpty && completed) {
    failedStep = flow.steps.length;
    failures.insert(0, 'errors after step ${flow.steps.length}');
  }
  final where = failedStep == null ? flow.name : flow.location(failedStep);
  if (failures.isNotEmpty && server._vmService != null) {
    failures.last += await server._why(
      flow: flow,
      step: failedStep,
      kind: kind,
      error: error,
      caught: caught,
      unmocked: run.missed.existsSync(),
    );
  }
  final reported = batch.report(flow, failedStep, cause, failures, emit);
  try {
    if (reportName != null &&
        (failures.isNotEmpty || run.missed.existsSync()) &&
        server._vmService != null) {
      final shot = await call('capture_screenshot');
      final image = shot.content.whereType<ImageContent>().first;
      final file = _flowScreenshot(build.root, reportName, index, image.data);
      failures.add(path_pkg.relative(file.path, from: build.root.path));
    }
  } catch (e) {
    failures.add('Screenshot unavailable: ${_brief(e)}');
  }
  FlowCoverage? coverage;
  if (warm != null && failures.isEmpty) {
    warm.mark('errors');
    try {
      coverage = await warm
          .coverage(server._vmService!)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Without a complete VM report this flow must run again.
    }
    warm.mark('coverage');
  }
  try {
    final missed = await run.close(passed: failures.isEmpty);
    if (missed != null) {
      onUnmocked?.call(missed);
      failures.add(
        onUnmocked == null ? 'Unmocked HTTP: $missed' : 'Unmocked HTTP',
      );
    }
  } catch (e) {
    failures.add('Cleanup: ${_brief(e)}');
  }
  if (failures.isEmpty) impact?.record(flow.name, coverage);
  final ready = run.ready;
  if (warm?.trace case final trace?) emit(trace);
  final status = reported > 0
      ? 'Evidence'
      : failures.isEmpty
      ? 'PASS'
      : 'FAIL';
  emit(
    '$status $where '
            '(${shell.timer.elapsedMilliseconds}ms'
            '${shell.vmMs == null ? "" : ", VM ${shell.vmMs}ms"}'
            '${ready == null ? "" : ", ready ${ready}ms"}) ${failures.skip(reported).join(" | ")}'
        .trimRight(),
  );
  return failures.isEmpty;
}

/// Validate once through Flutter, then share an immutable snapshot across
/// short-lived VMs. No flutter attach, discovery, or detached supervisors.
Future<int> runHeadlessFlows(Directory root, int workers, List<String> paths) =>
    _runFlows(root, workers, paths, stdout.writeln);

Future<int> _runFlows(
  Directory root,
  int workers,
  List<String> paths,
  void Function(String) emit, {
  _Guard? guard,
  bool all = false,
  List<HeadlessFlow>? trials,
}) async {
  if (workers < 1) throw const FormatException('Use a positive worker count.');
  root = root.absolute;
  final timer = Stopwatch()..start();
  final dir = Directory('${root.path}/flutterpilot/flows');
  final files = trials != null
      ? <File>[]
      : paths.isNotEmpty
      ? paths.map(File.new).toList()
      : (dir
            .listSync(followLinks: false)
            .where((f) => (f is File || f is Link) && f.path.endsWith('.json'))
            .map((f) {
              if (f is Link) {
                throw FormatException(
                  'Linked flow ${path_pkg.basename(f.path)}. Use a regular JSON file.',
                );
              }
              return f as File;
            })
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path)));
  if (trials == null && files.isEmpty) {
    throw const FormatException('No flows found.');
  }
  // Include the fixtures and launch command we actually read in this run.
  final inputs = GuardInputs(root, headlessPackageConfig(root));
  final flows = <HeadlessFlow>[...?trials];
  final total = trials?.length ?? files.length;
  for (final file in files) {
    try {
      flows.add(HeadlessFlow.read(root, file));
    } catch (e) {
      emit('FAIL ${path_pkg.basename(file.path)}: ${_brief(e)}');
    }
  }
  if (flows.isEmpty) {
    emit('0/$total passed');
    return 1;
  }
  final command = launchCommandFor(root, device: headless).command;
  if (command.first != headlessFlag) {
    throw const FormatException(
      'Flows need a plain flutter run with a device, optional target and '
      'inline --dart-define values in launch.json.',
    );
  }
  final candidate = HeadlessBuild(
    root,
    _guardTarget(root, command[1]),
    command.sublist(2),
  );
  final parent = File(headlessEntrypointFile(root)).parent
    ..createSync(recursive: true);
  final batch = FlowFailures();
  final invalid = total - flows.length;
  final impact = paths.isEmpty && trials == null ? FlowImpact(inputs) : null;
  var skipped = 0;
  if (guard != null) {
    await guard.prepare(candidate, inputs, emit);
    if (!all && guard.validated) {
      flows.removeWhere(
        (flow) =>
            !guard.failed.contains(flow.name) && impact!.unaffected(flow.name),
      );
      skipped = total - flows.length - invalid;
    }
    final order = {
      for (final flow in flows) flow: guard.priority(flow, impact!),
    };
    flows.sort((a, b) {
      final priority = order[a]!.compareTo(order[b]!);
      return priority != 0 ? priority : a.name.compareTo(b.name);
    });
    // A shared first wait says nothing about the impact of an edit on
    // subsequent steps. Reserve blocking for retries of known failures.
    if (!all &&
        impact!.changed.isEmpty &&
        flows.every((f) => guard.failed.contains(f.name))) {
      batch.schedule(flows);
    }
    guard.failed.clear();
  }
  impact?.begin(flows.map((f) => f.name));
  final build = guard?.build ?? candidate;
  final snapshot = guard?.snapshot ?? parent.createTempSync('flows-');
  final reportName = 'flows-${DateTime.now().microsecondsSinceEpoch}';
  try {
    if (guard == null) {
      final cache = FlowCache(inputs);
      final code = await build.assemble(
        trials == null ? stdout : stderr,
        snapshot: snapshot,
        cache: cache,
      );
      if (cache.changes != null) emit('Validated snapshot');
      if (code != 0) return 1;
    }
    var next = 0, passed = 0;
    Future<void> worker(int slot) async {
      while (!build.cancelled && next < flows.length) {
        final index = next++;
        final flow = flows[index];
        if (await batch.blocker(flow, index) case final source?) {
          emit(
            'BLOCKED ${flow.location(1)} not run, same startup wait as $source.',
          );
          continue;
        }
        final warm =
            guard?.shell(slot) ??
            (impact == null ? null : _GuardShell.once(build, snapshot));
        final ok = await _runFlow(
          build,
          snapshot,
          flow,
          index + 1,
          trials == null ? reportName : null,
          emit,
          warm,
          batch,
          impact: impact,
        );
        if (ok) {
          passed++;
        } else {
          guard?.failed.add(flow.name);
          if (trials != null) next = flows.length;
        }
        if (warm != null && (warm.retire || !ok)) {
          await warm.stop();
          guard?.slots[slot] = null;
        }
      }
    }

    final count = min(workers, flows.length);
    if (count > 0) {
      emit(
        'Build + snapshot ${timer.elapsedMilliseconds}ms, $count worker(s), layout ${flows.map((f) => f.windowSize).toSet().join(", ")}',
      );
    }
    await Future.wait(List.generate(count, worker));
    final after = GuardInputs(root, headlessPackageConfig(root));
    if (after.cacheable != inputs.cacheable ||
        after.rebuild(inputs) ||
        after.changed(inputs).isNotEmpty ||
        after.fixturesChanged(inputs)) {
      throw StateError('Inputs changed during check. Run fp check again.');
    }
    if (impact != null && !build.cancelled && after.cacheable) {
      impact.save();
      if (passed > 0 && passed + skipped == total) {
        impact.rememberBuild(
          File(path_pkg.join(snapshot.path, 'kernel_blob.bin')),
        );
      }
    }
    if (guard != null) {
      emit(
        '${next - batch.blocked} run, $skipped unaffected. Run all with fp check --all.',
      );
    }
    if (skipped == total && !build.cancelled) return 0;
    emit(
      '$passed/${total - skipped} passed in ${timer.elapsedMilliseconds}ms'
      '${batch.blocked == 0 ? "" : ", ${batch.blocked} blocked (fp flows runs each)"}'
      '${build.cancelled ? " (cancelled)" : ""}',
    );
    return !build.cancelled && passed + skipped == total ? 0 : 1;
  } finally {
    if (guard == null) {
      await build.close();
      snapshot.deleteSync(recursive: true);
    }
  }
}

/// Confirm in-memory cases on disk code. No provisional flow, failure
/// screenshot or stdout (MCP transport), and no live writer pin on the
/// private VMs. A failed replay must never cause a retry on the live app.
Future<String?> _saveTaskFlows(
  Map<File, HeadlessFlow> cases,
  StringBuffer message,
  bool Function() current,
  ToolProgress progress,
) async {
  final root = cases.keys.first.parent.parent.parent;
  final failures = <String>[];
  var stage = 'Building for fresh replay';
  final heartbeat = progress.requested
      ? Timer.periodic(progress.heartbeat, (_) => progress.tick(stage))
      : null;
  try {
    await progress.tick(stage);
    final result = await runZoned(
      () => _runFlows(root, 2, const [], (line) {
        if (line.startsWith('Build +')) {
          stage = 'Checking flows in fresh apps';
        }
        if (line.startsWith('FAIL ')) failures.add(line);
      }, trials: [...cases.values, ...cases.values]),
      zoneValues: {_SessionCall: null},
    );
    if (result != 0) {
      return 'Nothing saved. Fresh replay failed: ${failures.firstOrNull ?? "Build or replay incomplete."} Include setup from startup.';
    }
    if (progress.cancelled || !current()) {
      return 'Cancelled or app changed. Nothing saved.';
    }
    for (final MapEntry(key: file, value: flow) in cases.entries) {
      newProjectFile(
        root.path,
        file.path,
      ).createSync(recursive: true, exclusive: true);
      file.writeAsStringSync('${flow._source}\n');
      message.write('\nSaved ${flow._path} after 2 fresh replays.');
    }
    return null;
  } catch (e) {
    return 'Cannot finish saving. ${_brief(e)}';
  } finally {
    heartbeat?.cancel();
  }
}

final _changeName = RegExp(r'^[a-z0-9_][a-z0-9_-]*$');
final _changeText = RegExp(r'^[\p{L}\p{M}0-9 .,!:()-]+$', unicode: true);

// An unrelated heading or a negated result can also pass two clean
// replays. Leave rewording to manual review, even on a one-label screen.
bool _sameWording(String old, String text) {
  String shape(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'\b[0-9]{1,3}\b'), '#');
  return RegExp(r'\p{L}', unicode: true).hasMatch(old) &&
      shape(old) == shape(text);
}

/// Offer an observed alternative, never a verdict that it is correct.
/// No form values, hidden screens, guesses between ties or shell syntax.
String? flowChangeHint(
  Directory root,
  HeadlessFlow flow,
  int step,
  Map? screen,
) {
  final name = path_pkg.basenameWithoutExtension(flow.name);
  if (!_changeName.hasMatch(name) ||
      !path_pkg.equals(flow._path, 'flutterpilot/flows/$name.json') ||
      screen?['loading'] != false) {
    return null;
  }
  final args = chainStep(flow.steps[step - 1])?.arguments;
  final old = args?['text'];
  if (old is! String ||
      args?['exact'] != true ||
      args!.keys.any((k) => k != 'exact' && k != 'text') ||
      !TaskFlow.publicLabel(old)) {
    return null;
  }
  final labels =
      (screen?['labels'] as List?)?.whereType<String>().toSet() ?? {};
  if (labels.contains(old)) return null;
  final copy = TaskCopy(Directory('${root.path}/lib'));
  final words = old.toLowerCase().split(' ').where((w) => w.length > 2).toSet();
  final observed = labels
      .where(
        (s) =>
            labels.length == 1 ||
            s.toLowerCase().split(' ').any(words.contains),
      )
      .singleOrNull;
  if (observed == null ||
      !_changeText.hasMatch(observed) ||
      !_sameWording(old, observed) ||
      !copy.permits(observed)) {
    return null;
  }
  return 'Step $step expected "$old", saw "$observed" on screen. Only if intended: '
      "fp flows --accept ${flow.changeId(step, observed)} '$observed'";
}

/// A user-requested replacement, bound to the exact file and proposed text.
/// Recheck after replay so an edit made in the meantime is never accepted.
Future<int> acceptFlowChange(
  Directory root,
  String id,
  String text, {
  int workers = 2,
}) async {
  final parts = id.split(':');
  if (parts.length != 3 ||
      !_changeName.hasMatch(parts.first) ||
      !_changeText.hasMatch(text)) {
    throw const FormatException('Use the command from the failed check.');
  }
  final file = File('${root.path}/flutterpilot/flows/${parts.first}.json');
  void regular() {
    for (final entry in [file, file.parent, file.parent.parent]) {
      if (FileSystemEntity.isLinkSync(entry.path)) {
        throw const FormatException('Cannot update linked flows.');
      }
    }
  }

  regular();
  final old = HeadlessFlow.read(root, file);
  final step = int.tryParse(parts[1]) ?? 0;
  if (step < 1 ||
      step > old.steps.length ||
      old.changeId(step, text) != id ||
      !TaskCopy(Directory('${root.path}/lib')).permits(text)) {
    throw const FormatException('Stale or invalid change. Run fp check again.');
  }
  final raw = jsonDecode(old._source);
  final steps = raw is List ? raw : raw['steps'] as List;
  final target = steps[step - 1];
  final args = chainStep(target)?.arguments;
  if (target['tool'] != 'assert_widget' ||
      args?['exact'] != true ||
      args!.length != 2 ||
      args['text'] is! String ||
      !_sameWording(args['text'], text)) {
    throw const FormatException('Expected an exact text assertion.');
  }
  target['arguments']['text'] = text;
  final source = '${const JsonEncoder.withIndent('  ').convert(raw)}\n';
  final flow = HeadlessFlow.parse(root, file, source);
  if (await _runFlows(
        root,
        workers,
        [],
        stdout.writeln,
        trials: [flow, flow],
      ) !=
      0) {
    return 1;
  }
  final temp = File('${file.path}.$pid.tmp')..createSync(exclusive: true);
  try {
    temp.writeAsStringSync(source);
    regular();
    if (file.readAsStringSync() != old._source) {
      throw StateError('Flow changed during replay.');
    }
    temp.renameSync(file.path);
  } finally {
    if (temp.existsSync()) temp.deleteSync();
  }
  stdout.writeln('Accepted step $step in ${old._path}.');
  return 0;
}
