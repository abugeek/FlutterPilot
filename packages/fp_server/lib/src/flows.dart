part of '../fp_server.dart';

/// Same input as a session plan, optionally with a scenario and UTC clock.
/// Reject unsupported state instead of silently running against an empty DB.
class HeadlessFlow {
  HeadlessFlow(this.name, this.steps, this.seed, this._source, this._path);
  final String _path;
  final String _source;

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
          (k) => !const {'steps', 'scenario', 'clock'}.contains(k),
        ) ||
        steps is! List ||
        steps.isEmpty) {
      throw const FormatException(
        'Expected non-empty steps and optional scenario, clock.',
      );
    }
    if (!steps.any((s) => s is Map && s['tool'] == 'assert_widget')) {
      throw const FormatException(
        'Include an assert_widget to verify the result.',
      );
    }
    final clock = plan['clock'];
    if (clock != null &&
        (clock is! String ||
            !clock.endsWith('Z') ||
            DateTime.tryParse(clock) == null)) {
      throw const FormatException(
        'Use a UTC clock such as 2026-01-01T12:00:00Z.',
      );
    }
    final name = plan['scenario'];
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
                (m['body'] != null && m['body'] is! String),
          )) {
        throw FormatException(
          '$name: malformed mocks. Use URL patterns and string bodies.',
        );
      }
      seed['httpMocks'] = scenario.mocks;
      seed['channelMocks'] = scenario.channelMocks;
    }
    return HeadlessFlow(
      path_pkg.basename(file.path),
      steps,
      seed,
      source,
      path_pkg.relative(file.absolute.path, from: root.absolute.path),
    );
  }
}

String _brief(Object? value) {
  final line = Redaction.text('$value').replaceAll(RegExp(r'\s+'), ' ');
  return line.length <= 240 ? line : '${line.substring(0, 240)}…';
}

Map<String, String> _flowEnvironment(Directory root, Directory data) => {
  ...headlessEnvironment(root, path_pkg.basename(data.path)),
  'FLUTTERPILOT_FLOW': path_pkg.join(data.path, 'flow.json'),
  'HOME': data.path,
  if (Platform.isWindows) 'USERPROFILE': data.path,
  for (final key in ['TMPDIR', 'TMP', 'TEMP'])
    key: path_pkg.join(data.path, 'tmp'),
};

Future<bool> _runFlow(
  HeadlessBuild build,
  Directory snapshot,
  HeadlessFlow flow,
  int index,
  String reportName,
  void Function(String) emit,
  _GuardShell? warm,
) async {
  final data = warm?.data ?? snapshot.parent.createTempSync('flow-');
  final shell =
      warm ??
      HeadlessShell(
        build,
        snapshot.path,
        path_pkg.join(snapshot.path, 'kernel_blob.bin'),
        _flowEnvironment(build.root, data),
      );
  final server = FlutterPilotServer(
    projectRoot: build.root,
    callLog: false,
    staticTools: true,
  ).._flow = shell;
  Future<CallToolResult> call(
    String name, [
    Map<String, dynamic> args = const {},
  ]) => Future.sync(
    () => server._toolCallbacks[name]!(args, FlutterPilotServer._localExtra),
  );
  final failures = <String>[];
  int? ready, failedStep;
  var completed = false;
  try {
    File(
      path_pkg.join(data.path, 'flow.json'),
    ).writeAsStringSync(jsonEncode(flow.seed));
    final launch = await call('launch_app', {
      'device': headless,
    }).timeout(const Duration(seconds: 60));
    if (launch.isError == true) throw StateError('Headless launch failed.');
    ready = shell.timer.elapsedMilliseconds;
    final chain = await call('execute_action_chain', {'steps': flow.steps});
    final verdict = chain.structuredContent;
    if (chain.isError == true ||
        verdict?['passed'] != true ||
        verdict?['completedSteps'] != flow.steps.length ||
        verdict?['totalSteps'] != flow.steps.length) {
      final step = verdict?['failedStep'];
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
    }
    completed = failures.isEmpty;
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
  final missed = File('${data.path}/flow.json.unmocked');
  try {
    if ((failures.isNotEmpty || missed.existsSync()) &&
        server._vmService != null) {
      final shot = await call('capture_screenshot');
      final image = shot.content.whereType<ImageContent>().first;
      final dir = Directory(
        '${build.root.path}/flutterpilot/reports/$reportName',
      )..createSync(recursive: true);
      final file = File('${dir.path}/$index.png')
        ..writeAsBytesSync(base64Decode(image.data));
      failures.add(path_pkg.relative(file.path, from: build.root.path));
    }
  } catch (e) {
    failures.add('Screenshot unavailable: ${_brief(e)}');
  }
  try {
    try {
      if (warm != null && ready != null && !warm.retire) {
        await warm.park(server._vmService!).timeout(const Duration(seconds: 5));
      } else {
        await shell.stop();
      }
    } catch (e) {
      await shell.stop();
      failures.add('Restart: ${_brief(e)}');
    }
    // A request can arrive between the last error check and shell exit.
    if (missed.existsSync()) {
      failures.add('Unmocked HTTP: ${_brief(missed.readAsStringSync())}');
    }
  } finally {
    try {
      await server.stop();
    } finally {
      data.deleteSync(recursive: true);
    }
  }
  if (warm?.trace case final trace?) emit(trace);
  if (failures.isNotEmpty && completed) {
    failedStep = flow.steps.length;
    failures.insert(0, 'errors after step ${flow.steps.length}');
  }
  emit(
    '${failures.isEmpty ? "PASS" : "FAIL"} ${failedStep == null ? flow.name : flow.location(failedStep)} '
            '(${shell.timer.elapsedMilliseconds}ms'
            '${shell.vmMs == null ? "" : ", VM ${shell.vmMs}ms"}'
            '${ready == null ? "" : ", ready ${ready}ms"}) ${failures.join(" | ")}'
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
  void Function(String) emit, [
  _Guard? guard,
]) async {
  if (workers < 1) throw const FormatException('Use a positive worker count.');
  root = root.absolute;
  final timer = Stopwatch()..start();
  // Include the fixtures and launch command we actually read in this run.
  final inputs = guard == null
      ? null
      : GuardInputs(root, headlessPackageConfig(root));
  final dir = Directory('${root.path}/flutterpilot/flows');
  final files = paths.isNotEmpty
      ? paths.map(File.new).toList()
      : (dir
            .listSync(followLinks: false)
            .whereType<File>()
            .where((f) => f.path.endsWith('.json'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path)));
  if (files.isEmpty) throw const FormatException('No flows found.');
  final flows = <HeadlessFlow>[];
  for (final file in files) {
    try {
      flows.add(HeadlessFlow.read(root, file));
    } catch (e) {
      emit('FAIL ${path_pkg.basename(file.path)}: ${_brief(e)}');
    }
  }
  if (flows.isEmpty) {
    emit('0/${files.length} passed');
    return 1;
  }
  final command = launchCommandFor(root, device: headless).command;
  if (command.first != headlessFlag) {
    throw const FormatException(
      'Flows need a plain flutter run with a device, optional target and '
      'inline --dart-define values in launch.json.',
    );
  }
  final candidate = HeadlessBuild(root, command[1], command.sublist(2));
  final parent = File(headlessEntrypointFile(root)).parent
    ..createSync(recursive: true);
  if (guard != null) {
    await guard.prepare(candidate, inputs!, emit);
    final order = {
      for (final flow in flows)
        flow: flow.priority(guard.failed, guard.editedSource),
    };
    flows.sort((a, b) {
      final priority = order[a]!.compareTo(order[b]!);
      return priority != 0 ? priority : a.name.compareTo(b.name);
    });
    guard.failed.clear();
  }
  final build = guard?.build ?? candidate;
  final snapshot = guard?.snapshot ?? parent.createTempSync('flows-');
  final reportName = 'flows-${DateTime.now().microsecondsSinceEpoch}';
  try {
    if (guard == null) {
      final code = await build.assemble(stdout, snapshot: snapshot);
      if (code != 0) return 1;
    }
    var next = 0, passed = 0;
    Future<void> worker(int slot) async {
      while (!build.cancelled && next < flows.length) {
        final index = next++;
        final flow = flows[index];
        final warm = guard?.shell(slot);
        final ok = await _runFlow(
          build,
          snapshot,
          flow,
          index + 1,
          reportName,
          emit,
          warm,
        );
        if (ok) {
          passed++;
        } else {
          guard?.failed.add(flow.name);
        }
        if (warm != null && (warm.retire || !ok)) {
          await warm.stop();
          guard!.slots[slot] = null;
        }
      }
    }

    final count = min(workers, flows.length);
    emit(
      'Build + snapshot ${timer.elapsedMilliseconds}ms, $count worker(s), shell viewport',
    );
    await Future.wait(List.generate(count, worker));
    if (inputs != null) {
      final after = GuardInputs(root, headlessPackageConfig(root));
      if (after.rebuild(inputs) ||
          after.changed(inputs).isNotEmpty ||
          after.fixturesChanged(inputs)) {
        throw StateError('Inputs changed during check. Run fp check again.');
      }
    }
    emit(
      '$passed/${files.length} passed in ${timer.elapsedMilliseconds}ms${build.cancelled ? " (cancelled)" : ""}',
    );
    return !build.cancelled && passed == files.length ? 0 : 1;
  } finally {
    if (guard == null) {
      await build.close();
      snapshot.deleteSync(recursive: true);
    }
  }
}
