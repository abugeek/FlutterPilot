part of '../fp_server.dart';

/// Same input as a session plan, optionally with a scenario and UTC clock.
/// Reject unsupported state instead of silently running against an empty DB.
class HeadlessFlow {
  HeadlessFlow(this.name, this.steps, this.seed);

  final String name;
  final List steps;
  final Map<String, dynamic> seed;

  factory HeadlessFlow.read(Directory root, File file) {
    final raw = jsonDecode(file.readAsStringSync());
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
                (m['body'] != null && m['body'] is! String),
          )) {
        throw FormatException(
          '$name: malformed mocks. Use URL patterns and string bodies.',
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

HeadlessShell _flowShell(
  HeadlessBuild build,
  Directory snapshot,
  Directory data,
) => HeadlessShell(
  build,
  snapshot.path,
  path_pkg.join(snapshot.path, 'kernel_blob.bin'),
  {
    ...headlessEnvironment(build.root, path_pkg.basename(data.path)),
    'FLUTTERPILOT_FLOW': path_pkg.join(data.path, 'flow.json'),
    'HOME': data.path,
    if (Platform.isWindows) 'USERPROFILE': data.path,
    for (final key in ['TMPDIR', 'TMP', 'TEMP'])
      key: path_pkg.join(data.path, 'tmp'),
  },
);

Future<bool> _runFlow(
  HeadlessBuild build,
  Directory snapshot,
  HeadlessFlow flow,
  int index,
) async {
  if (chainStep(flow.steps.last)?.tool == 'assert_recovered') {
    return _replayProbe(build, snapshot, flow, index);
  }
  final data = snapshot.parent.createTempSync('flow-');
  final shell = _flowShell(build, snapshot, data);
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
  int? ready;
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
      final tool = step is int && step > 0 && step <= flow.steps.length
          ? chainStep(flow.steps[step - 1])?.tool
          : null;
      final reason =
          verdict?['failureReason'] ??
          chain.content.whereType<TextContent>().firstOrNull?.text ??
          'Incomplete action chain';
      failures.add(
        '${step == null ? "chain" : "step $step ${tool ?? ""}"}: ${_brief(reason)}',
      );
    }
    // There is no next tool call on a disposable VM to report late
    // failures. Cover the SDK's quiet window even for read-only chains.
    if (failures.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    final errors = await call('get_errors');
    final report = errors.structuredContent;
    if (errors.isError == true ||
        report?['status'] == 'unavailable' ||
        report?['hasErrors'] != false) {
      failures.add(
        _brief(
          errors.content.whereType<TextContent>().firstOrNull?.text ??
              'Cannot read errors',
        ),
      );
    }
  } catch (e) {
    failures.add(_brief(e));
  } finally {
    final missed = File('${data.path}/flow.json.unmocked');
    try {
      if ((failures.isNotEmpty || missed.existsSync()) &&
          server._vmService != null) {
        final shot = await call('capture_screenshot');
        final image = shot.content.whereType<ImageContent>().first;
        final dir = Directory(
          '${build.root.path}/flutterpilot/reports/${path_pkg.basename(snapshot.path)}',
        )..createSync(recursive: true);
        final file = File('${dir.path}/$index.png')
          ..writeAsBytesSync(base64Decode(image.data));
        failures.add(path_pkg.relative(file.path, from: build.root.path));
      }
    } catch (e) {
      failures.add('Screenshot unavailable: ${_brief(e)}');
    } finally {
      try {
        await Future.wait([shell.stop(), server.stop()]);
        // A request can arrive between the last error check and shell exit.
        if (missed.existsSync()) {
          failures.add('Unmocked HTTP: ${_brief(missed.readAsStringSync())}');
        }
      } finally {
        data.deleteSync(recursive: true);
      }
    }
  }
  stdout.writeln(
    '${failures.isEmpty ? "PASS" : "FAIL"} ${flow.name} '
            '(${shell.timer.elapsedMilliseconds}ms'
            '${shell.vmMs == null ? "" : ", VM ${shell.vmMs}ms"}'
            '${ready == null ? "" : ", ready ${ready}ms"}) ${failures.join(" | ")}'
        .trimRight(),
  );
  return failures.isEmpty;
}

/// Validate once through Flutter, then share an immutable snapshot across
/// short-lived VMs. No flutter attach, discovery, or detached supervisors.
Future<int> runHeadlessFlows(
  Directory root,
  int workers,
  List<String> paths,
) async {
  if (workers < 1) throw const FormatException('Use a positive worker count.');
  root = root.absolute;
  final timer = Stopwatch()..start();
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
      stdout.writeln('FAIL ${path_pkg.basename(file.path)}: ${_brief(e)}');
    }
  }
  if (flows.isEmpty) {
    stdout.writeln('0/${files.length} passed');
    return 1;
  }
  final command = launchCommandFor(root, device: headless).command;
  if (command.first != headlessFlag) {
    throw const FormatException(
      'Flows need a plain flutter run with a device, optional target and '
      'inline --dart-define values in launch.json.',
    );
  }
  final build = HeadlessBuild(root, command[1], command.sublist(2));
  final parent = File(headlessEntrypointFile(root)).parent
    ..createSync(recursive: true);
  final snapshot = parent.createTempSync('flows-');
  try {
    final code = await build.assemble(stdout, snapshot: snapshot);
    if (code != 0) return 1;
    var next = 0, passed = 0;
    Future<void> worker() async {
      while (!build.cancelled && next < flows.length) {
        final index = next++;
        if (await _runFlow(build, snapshot, flows[index], index + 1)) passed++;
      }
    }

    final count = min(workers, flows.length);
    stdout.writeln(
      'Build + snapshot ${timer.elapsedMilliseconds}ms, $count worker(s), shell viewport',
    );
    await Future.wait(List.generate(count, (_) => worker()));
    stdout.writeln(
      '$passed/${files.length} passed in ${timer.elapsedMilliseconds}ms${build.cancelled ? " (cancelled)" : ""}',
    );
    return !build.cancelled && passed == files.length ? 0 : 1;
  } finally {
    await build.close();
    snapshot.deleteSync(recursive: true);
  }
}
