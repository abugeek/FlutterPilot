part of '../fp_server.dart';

File _writeCase(Directory root, String name, String json) {
  final dir = Directory('${root.path}/flutterpilot/flows');
  var file = File('${dir.path}/$name.json');
  for (var n = 2; file.existsSync() && file.readAsStringSync() != json; n++) {
    file = File('${dir.path}/$name-$n.json');
  }
  if (!file.existsSync()) {
    newProjectFile(
      root.path,
      file.path,
    ).createSync(exclusive: true, recursive: true);
    file.writeAsStringSync(json);
  }
  return file;
}

/// Candidates are ordinary action chains. Keep one short route to each
/// result, and give different entry points a turn before revisiting one.
class _Journeys {
  final candidates = <String, _Path>{};
  final attempted = <String>{}, starts = <String>{};
  final saved = <String>[];
  int replayCount = 0;

  void consider(_Path steps, _Observation result) {
    if (steps.isEmpty ||
        steps.length > 5 ||
        result.issues.isNotEmpty ||
        result.content.isEmpty) {
      return;
    }
    final keys = <String>{};
    final taps = <_Step>[];
    for (final raw in steps) {
      final step = chainStep(raw)!;
      final key = journeyKey(step.arguments['key']);
      if (step.tool != 'tap_widget' ||
          key == null ||
          !keys.add(key) ||
          !recordableStep(step)) {
        return;
      }
      taps.add(_step('tap_widget', {'key': key}));
    }
    final checks = [
      for (final text in result.content)
        if (!keys.contains(text))
          _step('assert_widget', {'text': text, 'exact': true}),
    ];
    if (checks.isEmpty || !checks.every((c) => recordableStep(chainStep(c)!))) {
      return;
    }
    final id = jsonEncode(checks);
    if (attempted.contains(id)) return;
    final path = [...taps, ...checks];
    if ((candidates[id]?.length ?? 99) > path.length) candidates[id] = path;
  }

  _Path? take() {
    if (candidates.isEmpty) return null;
    String start(_Path path) => chainStep(path.first)!.arguments['key'];
    int rank(_Path path) =>
        (starts.contains(start(path)) ? 10 : 0) + path.length;
    final pick = candidates.entries.reduce(
      (a, b) => rank(a.value) <= rank(b.value) ? a : b,
    );
    attempted.add(pick.key);
    starts.add(start(pick.value));
    return candidates.remove(pick.key);
  }
}

/// Never persist an arbitrary string from the app's HTTP marker (older
/// SDKs return a host). Even path segments may be names or credentials.
Set<String> requestShapes(String marker) => marker
    .split(',')
    .where(
      (s) => RegExp(
        r'^(GET|HEAD|POST|PUT|PATCH|DELETE|OTHER) [0-9]{1,2}(\?)?$',
      ).hasMatch(s),
    )
    .toSet();

void _mockTemplate(Directory report, Set<String> shapes, StringBuffer summary) {
  final file = File('${report.path}/mock-template.json');
  final hints = shapes.isEmpty ? ['unknown'] : shapes;
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'description':
          'Replace each pattern, HTTP status and synthetic JSON body. '
          'Hints show method, path segment count and presence of a query (?). '
          'Requests with the same shape are grouped. Patterns match URL substrings only.',
      'mocks': [
        for (final hint in hints)
          {'urlPattern': '<replace: $hint>', 'statusCode': 200, 'body': '{}'},
      ],
    }),
  );
  summary.writeln(
    'Blocked HTTP. See mock-template.json beside report.txt. '
    'Fill URL patterns, status codes and synthetic response bodies. '
    'Merge into a mocks-only flutterpilot/scenarios/NAME.json, wire DioPilotInterceptor and rerun with --scenario NAME.',
  );
}

/// Use fp flows itself, including late app errors and blocked HTTP. Keep
/// validation screenshots separate from numbered exploration findings.
Future<String?> _verifyJourney(
  HeadlessBuild build,
  Directory snapshot,
  _Path steps,
  String? scenario,
  Duration Function() left,
  void Function(String) emit,
  int Function() next,
  void Function(String) onUnmocked,
) async {
  final slug = steps
      .where((s) => s['tool'] == 'tap_widget')
      .map((s) => chainStep(s)!.arguments['key'])
      .join('-')
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{M}]+', unicode: true), '-');
  final name = 'journey-${String.fromCharCodes(slug.runes.take(48))}';
  final json = const JsonEncoder.withIndent(
    '  ',
  ).convert({'scenario': ?scenario, 'steps': steps});
  final root = build.root;
  final flow = HeadlessFlow.parse(root, File('${root.path}/$name.json'), json);
  flow.seed['exploreTemplate'] = true;
  for (var i = 0; i < 3; i++) {
    if (build.cancelled || left().inSeconds < 4) return null;
    // The normal flow timeouts may exceed the remaining search budget.
    // At that deadline stop the shells and still await the runner's cleanup.
    final deadline = Timer(left(), () {
      if (!build.cancelled) unawaited(build.close());
    });
    final ok = await _runFlow(
      build,
      snapshot,
      flow,
      next(),
      '${path_pkg.basename(snapshot.path)}/validation',
      (line) => emit('$line (candidate replay ${i + 1}/3)'),
      null,
      FlowFailures(),
      onUnmocked: onUnmocked,
    ).whenComplete(deadline.cancel);
    if (!ok || build.cancelled || left() <= Duration.zero) return null;
  }
  final file = _writeCase(root, name, json);
  return path_pkg.relative(file.path, from: root.path);
}
