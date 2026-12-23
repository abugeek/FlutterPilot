import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'feature_probe.dart';
import 'feature_store.dart';

// The planner may describe actions and checks. It cannot add a command,
// change the feature brief or authorize a restart.
const plannerInstructions =
    'Propose independent acceptance tests for the brief. Read relevant app sources. '
    'Use stable keys, non-sensitive sample values and exact expected outcomes. '
    'With visual.checkpoints, end each case on a distinct user-visible state. '
    'Check opening, editing and saving separately when applicable. Use an '
    'expected key visible at every requested width. Do not repeat earlier actions. '
    'Do not run the app, write files or call other agents. Return only '
    '{"criteria":[{"name":"short case","actions":[{"enter":"field","text":"Ada"},{"tap":"Save"}],'
    '"expect":{"key":"result","text":"Ada"},"reopen":null}]}. '
    'Other actions are {"wait":"key"} and {"route":"/home"}. '
    'For persisted data, supply reopen as an array of only route, wait or tap actions '
    'to open the saved record from a new process. Never repeat the save. '
    'All reopen checks run after all ordinary cases. Keep each expected value intact.';

/// One command's adapter calls, including parallel reviewers and failures.
/// Keep only counts and timings. An unmetered call invalidates the total.
class AgentStats {
  final List<FeatureJson> _calls = [];

  Future<FeatureJson> measure(
    String role,
    FeatureJson request,
    Future<FeatureJson> Function(FeatureJson call) send,
  ) async {
    final call = <String, dynamic>{
      'role': role,
      if (request['attempt'] is int) 'attempt': request['attempt'],
      if (role == 'builder' && request['candidate'] is int)
        'candidate': request['candidate']
      else if (role == 'builder' && request['phase'] == 'repair')
        'repair': true,
      'answered': false,
    };
    _calls.add(call);
    final clock = Stopwatch()..start();
    try {
      final response = await send(call);
      call['answered'] = true;
      return response;
    } finally {
      call['elapsedMs'] = clock.elapsedMilliseconds;
    }
  }

  static void readUsage(FeatureJson call, Object? usage) {
    bool count(Object? n) => n is int && n >= 0 && n <= 1000000000;
    if (usage is! Map ||
        !count(usage['inputTokens']) ||
        !count(usage['outputTokens'])) {
      return;
    }
    call['inputTokens'] = usage['inputTokens'];
    call['outputTokens'] = usage['outputTokens'];
    final cached = usage['cachedInputTokens'];
    if (count(cached) && cached <= usage['inputTokens']) {
      call['cachedInputTokens'] = cached;
    }
  }

  FeatureJson get summary {
    int sum(String key) => _calls.fold(0, (n, c) => n + (c[key] as int? ?? 0));
    final reported = _calls.where((c) => c.containsKey('inputTokens')).length;
    final input = sum('inputTokens'), output = sum('outputTokens');
    final layoutCalls = _calls
        .where((c) => c['role'] == 'layout' || c['role'] == 'critique')
        .length;
    final candidates = _calls.where((c) => c.containsKey('candidate')).length;
    return {
      'calls': _calls.length,
      if (layoutCalls > 0) 'layoutCalls': layoutCalls,
      'repairCalls': _calls.where((c) => c['repair'] == true).length,
      if (candidates > 0) 'candidateCalls': candidates,
      'reportedCalls': reported,
      if (reported > 0) ...{
        'inputTokens': input,
        'outputTokens': output,
        if (_calls.where((c) => c.containsKey('cachedInputTokens')).length ==
            reported)
          'cachedInputTokens': sum('cachedInputTokens'),
        if (reported == _calls.length) 'totalTokens': input + output,
      },
    };
  }

  FeatureJson get report => {...summary, 'byCall': _calls};
}

String _builderInstructions(FeatureJson request) {
  final surfaces = request['preparation']?['surfaces'];
  final grid = surfaces is! List || surfaces.contains('grid');
  return [
    'Read project sources in the current directory. Reuse app components and theme. '
        'Hot reload preserves mounted State and skips main and initState. '
        'Place control keys directly on the asserted widgets.',
    if (request.containsKey('fieldGuidance'))
      'Rebuild on typing and programmatic clear with ValueListenableBuilder or equivalent.',
    if (grid)
      'Check long labels at 2×. Treat gridSpace as a trial height. Never shrink text or targets for density.',
    if (request.containsKey('evidence'))
      'Match findings by phase and state. Preserve passing screens.',
    if (request.containsKey('targets'))
      'Preserve every passing session while fixing failures.',
    if (request.containsKey('candidate'))
      'Use candidate number and priorCandidates for a distinct repair against the original sources.',
    if (request.containsKey('repairHistory'))
      'Verify repairHistory associations.',
    'Return JSON only, with edits [{path,before,after}] under lib/. Match before exactly once '
        'including indentation. LF and CRLF are adapted. Use null only for new files. Do not edit files directly.',
  ].join(' ');
}

/// Team executables must be explicitly selected by the CLI caller. A plan
/// received from an app or checked into a repo cannot select an executable.
class FeatureTeam {
  final AgentStats? stats;

  FeatureTeam(FeatureJson specification, {this.stats}) {
    const roles = {
      'planner',
      'layout',
      'critique',
      'builder',
      'design',
      'testing',
      'performance',
    };
    if (specification.containsKey('layout') !=
            specification.containsKey('critique') ||
        (specification.containsKey('layout') &&
            !specification.containsKey('builder'))) {
      throw const FormatException(
        'Use layout and critique together with a builder.',
      );
    }
    if (specification.isEmpty || !specification.keys.every(roles.contains)) {
      throw const FormatException(
        'Team roles are planner, layout, critique, builder, design, testing and performance.',
      );
    }
    for (final entry in specification.entries) {
      final argv = entry.value;
      if (argv is! List ||
          argv.isEmpty ||
          argv.length > 32 ||
          argv.any(
            (a) =>
                a is! String ||
                a.isEmpty ||
                a.length > 4096 ||
                a.contains('\u0000'),
          )) {
        throw const FormatException(
          'Each team member needs a local argv array.',
        );
      }
      commands[entry.key] = argv.cast<String>();
    }
  }
  final commands = <String, List<String>>{};
  bool get builder => commands.containsKey('builder');
  bool get reviewsLayout => commands.containsKey('layout');
  Iterable<String> get reviewers =>
      commands.keys.where(const {'design', 'testing', 'performance'}.contains);

  Future<FeatureJson> ask(
    Directory root,
    String role,
    FeatureJson request,
    Duration timeout,
  ) {
    Future<FeatureJson> send(FeatureJson? call) =>
        _ask(root, role, request, timeout, call);
    return stats?.measure(role, request, send) ?? send(null);
  }

  Future<FeatureJson> _ask(
    Directory root,
    String role,
    FeatureJson request,
    Duration timeout,
    FeatureJson? call,
  ) async {
    final answer = await _run(
      root,
      commands[role]!,
      timeout,
      input: {
        'version': 1,
        'role': role,
        if (request['context']?['design']?['conventions'] != null)
          'sourceGuidance':
              'Use context.design.conventions only for matching widget roles. Locations refer to pre-edit sources. Prioritize the brief, designSpec and measured styles. A different value alone is not a defect.',
        if (request.containsKey('designMemory'))
          'designGuidance':
              'Use designMemory as advisory examples for matching roles, viewport, theme, direction and scale. Inspect the cited app component before copying it. The brief, explicit designSpec and live designBaseline take priority. Check projectStyleDrift against intent.',
        'instructions': role == 'planner'
            ? plannerInstructions
            : role == 'layout'
            ? 'Propose a layout before code. Return JSON with three short strings: hierarchy, responsive, states. Explain the component hierarchy and reused roles, how constraints and keyboard insets work, and state transitions. Resolve feedback when provided. No edits or tools.'
            : role == 'critique'
            ? 'Review the proposed layout independently against the brief, measured constraints, existing styles and required transitions before any edit. Reject specific usability or feasibility defects with actionable corrections. Do not claim to have seen a rendered draft. No edits or tools. Return JSON {passed:bool,findings:[short strings]}.'
            : role == 'builder'
            ? _builderInstructions(request)
            : 'Review independently. Check every named session in evidence.targets when present. Match visual.artifacts to the measured phase, state and viewport. Only describe images you actually received. Use the current project and evidence for your role. Do not edit or drive the app. Return JSON {passed:bool,findings:[short strings]}. Mark unavailable evidence as a failure.',
        ...request,
        if (call != null) 'reportUsage': true,
      },
    );
    if (answer.code != 0 || answer.clipped) {
      throw StateError('$role adapter failed or exceeded the response budget.');
    }
    final value = jsonDecode(answer.text);
    if (value is! FeatureJson) {
      throw const FormatException('Adapter response must be a JSON object.');
    }
    if (call != null) AgentStats.readUsage(call, value.remove('usage'));
    if (role == 'planner') return value;
    if (role == 'layout') {
      const keys = {'hierarchy', 'responsive', 'states'};
      if (value.length != keys.length ||
          !keys.every(
            (k) =>
                value[k] is String &&
                (value[k] as String).trim().isNotEmpty &&
                (value[k] as String).length <= 600,
          )) {
        throw const FormatException('Invalid layout proposal.');
      }
      return value;
    }
    if (role == 'builder') {
      if (value.length != 1 || value['edits'] is! List) {
        throw const FormatException('Expected a single edits array.');
      }
    } else {
      final notes = value['findings'];
      if ((role == 'critique' && value.length != 2) ||
          value['passed'] is! bool ||
          notes is! List ||
          notes.length > 12 ||
          notes.any(
            (n) => n is! String || n.trim().isEmpty || n.length > 512,
          ) ||
          (value['passed'] == false && notes.isEmpty)) {
        throw FormatException(
          '$role must report passed and up to 12 findings. A rejection requires a reason.',
        );
      }
      return {'passed': value['passed'], 'findings': notes};
    }
    return value;
  }
}

Future<({int code, String text, bool clipped})> _run(
  Directory root,
  List<String> argv,
  Duration timeout, {
  FeatureJson? input,
}) async {
  final data = input == null ? null : utf8.encode(jsonEncode(input));
  if (data != null && data.length > 1024 * 1024) {
    throw const FormatException('Adapter input exceeds 1 MiB.');
  }
  final process = await Process.start(
    argv.first,
    argv.skip(1).toList(),
    workingDirectory: root.path,
  );
  var exited = false;
  process.exitCode.then((_) => exited = true);
  final buffer = BytesBuilder(copy: false);
  var clipped = false;
  void capture(List<int> bytes) {
    if (buffer.length + bytes.length > 512 * 1024) {
      clipped = true;
    } else if (!clipped) {
      buffer.add(bytes);
    }
  }

  final drain = process.stdout.forEach(capture);
  final errors = input == null
      ? process.stderr.forEach(capture)
      : process.stderr.drain<void>();
  try {
    return await (() async {
      if (data != null) process.stdin.add(data);
      await process.stdin.close();
      final code = await process.exitCode;
      await Future.wait([drain, errors]);
      return (
        code: code,
        text: utf8.decode(buffer.takeBytes(), allowMalformed: input == null),
        clipped: clipped,
      );
    })().timeout(timeout);
  } on Object {
    // On Windows the adapter can be a launcher for an inference process.
    // Terminate that tree before killing the parent and losing the PID link.
    if (!exited && Platform.isWindows) {
      try {
        await Process.run('taskkill', [
          '/PID',
          '${process.pid}',
          '/T',
          '/F',
        ]).timeout(const Duration(seconds: 5));
      } on Object {
        // Fall back to the direct child below.
      }
    }
    if (!exited) process.kill();
    rethrow;
  }
}

/// Keep source locations and known failure categories. Test output may
/// include app data, secret values and absolute developer paths.
FeatureJson qualityDiagnostics(String text) {
  final source = RegExp(
    r'(?:^|[/\s(])((?:test|lib)/[\w./-]{1,240}\.dart:\d{1,7}:\d{1,7})\b',
    multiLine: true,
  );
  final paths = source
      .allMatches(text.replaceAll('\\', '/'))
      .map((m) => m[1]!)
      .where((path) => !path.contains('..'))
      .take(30)
      .toSet()
      .take(6)
      .toList();
  final failures = [
    for (final key in const [
      'pumpAndSettle timed out',
      'A RenderFlex overflowed',
      'No MaterialLocalizations found',
      'No Material widget found',
      'setState() called after dispose',
      'Multiple widgets used the same GlobalKey',
      'Compilation failed',
    ])
      if (text.contains(key)) key,
  ];
  return {
    if (paths.isNotEmpty) 'locations': paths,
    if (failures.isNotEmpty) 'diagnostics': failures,
  };
}

/// Only explicit CLI flags run project tooling. Unknown test impact falls
/// back to the complete unit/widget suite. A missing test suite cannot pass.
Future<FeatureJson> runQualityCommands(
  Directory root,
  FeatureJson intelligence, {
  required String tests,
  required bool analyze,
  required Duration timeout,
}) async {
  final results = <FeatureJson>[];
  Future<void> check(String kind, List<String> argv) async {
    final result = await _run(root, argv, timeout);
    results.add({
      'kind': kind,
      'passed': result.code == 0,
      'exitCode': result.code,
      if (kind == 'test')
        'selection': argv.length > 3 ? argv.skip(3).toList() : 'all',
      if (result.code != 0) ...qualityDiagnostics(result.text),
      if (result.clipped) 'outputTruncated': true,
      if (result.code != 0)
        'reason':
            'Reproduce with ${argv.join(" ")} and inspect its diagnostics.',
    });
  }

  if (analyze) await check('analyze', ['dart', 'analyze', 'lib']);
  if (tests != 'none') {
    final impact = intelligence['impact'] as Map?;
    final files = impact?['tests'];
    final certain =
        impact?['partial'] != true &&
        impact?['unknown'] != true &&
        intelligence['partial'] != true;
    final selected = <String>[];
    if (tests == 'affected' && certain && files is List && files.length <= 24) {
      for (final path in files) {
        if (path is! String ||
            !RegExp(r'^test/[\w/.-]+_test\.dart$').hasMatch(path) ||
            !checkedFile(root, path).existsSync()) {
          selected.clear();
          break;
        }
        selected.add(path);
      }
    }
    await check('test', ['flutter', 'test', '--no-pub', ...selected]);
  }
  return {
    'checks': results,
    'passed': results.every((e) => e['passed'] == true),
  };
}
