import 'dart:convert';
import 'fixture.dart';
import 'smoke.dart';
import 'visual_review.dart';

part 'feature_checkpoints.dart';
part 'feature_reopen.dart';

typedef FeatureJson = Map<String, dynamic>;
typedef FeatureCall = Future<FeatureJson> Function(String, FeatureJson);

// FrameBudgetProfiler exposes a rolling window of this many samples.
const _maxFrames = 120;

/// Feature files describe checks only. Executable agents, local test commands,
/// permissions to edit files and repeat actions are never read from them.
class FeaturePlan {
  FeaturePlan(this.data) {
    const keys = {
      'id',
      'brief',
      'focus',
      'cases',
      'restoreTheme',
      'references',
      'visual',
      'performance',
      'afterRestart',
    };
    if (!data.keys.every(keys.contains) ||
        data['id'] is! String ||
        !validId.hasMatch(id) ||
        data['brief'] is! String ||
        brief.trim().isEmpty ||
        brief.length > 4000 ||
        (data.containsKey('focus') &&
            (data['focus'] is! String || focus!.length > 250)) ||
        (data.containsKey('visual') && data['visual'] is! FeatureJson)) {
      throw const FormatException(
        'Use a short id, brief, cases and optional focus, references, restoreTheme, visual or performance.',
      );
    }
    if (data.containsKey('references')) {
      final list = data['references'];
      if (list is! List ||
          list.length > 4 ||
          list.any((v) => v is! String || v.trim().isEmpty || v.length > 160)) {
        throw const FormatException('Use up to four reference keys.');
      }
    }
    if (data.containsKey('performance')) {
      final spec = data['performance'];
      if (spec is! FeatureJson ||
          !spec.keys.every(const {'minFrames', 'maxJankPercent'}.contains) ||
          spec['maxJankPercent'] is! num ||
          !(spec['maxJankPercent'] as num).isFinite ||
          spec['maxJankPercent'] < 0 ||
          spec['maxJankPercent'] > 100 ||
          (spec.containsKey('minFrames') &&
              (spec['minFrames'] is! int ||
                  spec['minFrames'] < 1 ||
                  spec['minFrames'] > _maxFrames))) {
        throw const FormatException(
          'Performance needs maxJankPercent (0–100) and optional minFrames (1–$_maxFrames).',
        );
      }
    }
    validateFixture(fixture);
    validateVisualReview(reviewSpec);
    if (visual.containsKey('states') && data['performance'] != null) {
      throw const FormatException(
        'Run visual states in debug separately from profiling.',
      );
    }
    for (final phase in phases) {
      final args = phase['steps'].last['arguments'] as FeatureJson;
      bool named(String key) =>
          args[key] is String && (args[key] as String).trim().isNotEmpty;
      final field = named('key') || named('target');
      final count = named('type') && args['count'] is int && args['count'] >= 0;
      if (!args.keys.every(
            const {
              'key',
              'target',
              'text',
              'exact',
              'visibility',
              'enabled',
              'type',
              'count',
            }.contains,
          ) ||
          !(field || named('text') || count) ||
          (args.containsKey('key') && !named('key')) ||
          (args.containsKey('target') && !named('target')) ||
          (args.containsKey('key') && args.containsKey('target')) ||
          (args.containsKey('text') && args['text'] is! String) ||
          (args.containsKey('enabled') &&
              (!field ||
                  args['enabled'] is! bool ||
                  args.containsKey('text') ||
                  args.containsKey('visibility'))) ||
          (args.containsKey('exact') &&
              (args['exact'] is! bool || !args.containsKey('text'))) ||
          (args.containsKey('visibility') &&
              !const {
                'present',
                'visible',
                'actionable',
              }.contains(args['visibility'])) ||
          ((args.containsKey('type') || args.containsKey('count')) &&
              (!count || args.length != 2))) {
        throw const FormatException(
          'Each case must end with a specific widget, field, text or count assertion.',
        );
      }
    }
    checkpoints = _checkpointAnchors(this);
    if (needsRestart) _validateRestart();
  }

  late final Map<String, String> checkpoints;
  FeatureJson get reviewSpec => {...visual}..remove('checkpoints');

  // Explicit design rules, style samples and reference pairs belong to
  // the final screen. A local state list replaces the default, e.g. a
  // real keyboard is required only on the step that enters text.
  FeatureJson checkpointSpec(String name) {
    final map = visual['checkpoints'];
    final entry = map is Map ? map[name] : null;
    return {
      if (name == lastPhaseName)
        ...reviewSpec
      else
        for (final field in ['viewports', 'states', 'preview', 'failOn'])
          if (visual.containsKey(field)) field: visual[field],
      if (entry is Map) 'states': entry['states'],
    };
  }

  String get lastPhaseName {
    final phase = data['cases'].last as Map;
    return phase.containsKey('retry')
        ? '${phase["name"]} (retry)'
        : phase['name'] as String;
  }

  bool get needsRestart => data.containsKey('afterRestart');

  Set<String> get reviewStates => {
    for (final name in checkpoints.keys)
      ...?(checkpointSpec(name)['states'] as List?)?.cast<String>(),
    ...?(visual['states'] as List?)?.cast<String>(),
  };

  // Only classify the planned interaction. Never send form data or example
  // values to the builder. Restart readback cannot enter text.
  bool get exercisesTextFields {
    for (final phase in phases) {
      for (final step in phase['steps'] as List) {
        if (step['tool'] == 'enter_text') return true;
        if (step['tool'] == 'fill_form') {
          final fields = step['arguments']['fields'];
          if (fields is Map && fields.values.any((v) => v is String)) {
            return true;
          }
        }
      }
    }
    return false;
  }

  // Give the builder the concrete keys its tests depend on, without
  // forwarding typed values, mock bodies or expected user data.
  Map<String, List<String>> get controls {
    final byTool = <String, Set<String>>{};
    for (final phase in [...phases, if (needsRestart) ...readback.phases]) {
      for (final step in phase['steps'] as List) {
        final args = step['arguments'] as FeatureJson;
        final tool = step['tool'] as String;
        if (tool == 'press_key') continue;
        final key = args['key'] ?? args['target'];
        if (key is String && key.isNotEmpty && key.length <= 200) {
          (byTool[tool] ??= {}).add(key);
        }
      }
    }
    return byTool.map((tool, keys) => MapEntry(tool, keys.toList()));
  }

  // The readback is a second, independently validated feature. It cannot
  // set up data again, change the assertion, or request another launch.
  FeaturePlan get readback {
    final cases = data['afterRestart'];
    if (cases is! List) {
      throw const FormatException('afterRestart must be a list of cases.');
    }
    final selected = {
      for (final c in cases.whereType<Map>())
        if (checkpoints.containsKey(c['name']))
          c['name']: visual['checkpoints'] is Map
              ? visual['checkpoints'][c['name']]
              : checkpoints[c['name']],
    };
    return FeaturePlan({
      'id': id,
      'brief': brief,
      'cases': cases,
      'visual': {
        for (final k in [
          'preview',
          'viewports',
          'designSpec',
          'states',
          'failOn',
        ])
          if (visual.containsKey(k)) k: visual[k],
        if (selected.isNotEmpty) 'checkpoints': selected,
      },
    });
  }

  void _validateRestart() {
    if (data.containsKey('performance')) {
      throw const FormatException(
        'Run profile measurements separately from restart checks.',
      );
    }
    final prior = {for (final c in data['cases']) c['name']: c};
    for (final c in readback.phases) {
      final original = prior[c['name']];
      final steps = c['steps'] as List;
      final expected = steps.last['arguments'] as FeatureJson;
      final saved = original?['steps'].last['arguments'];
      if (original == null ||
          original.containsKey('retry') ||
          c.length != 2 ||
          !c.containsKey('name') ||
          !expected.keys.every(const {'key', 'text', 'exact'}.contains) ||
          expected['key'] is! String ||
          expected['text'] is! String ||
          (expected['text'] as String).trim().isEmpty ||
          expected['exact'] != true ||
          saved is! Map ||
          saved.length != expected.length ||
          !expected.entries.every((e) => saved[e.key] == e.value)) {
        throw const FormatException(
          'Each afterRestart case needs the original name and the same final exact key and nonempty text assertion. No setup, reviews or retries.',
        );
      }
      for (final step in steps.take(steps.length - 1)) {
        final args = step['arguments'] as FeatureJson;
        final arg = switch (step['tool']) {
          'navigate_to' => 'route',
          'tap_widget' || 'wait_for' => 'key',
          _ => null,
        };
        if (arg == null ||
            args.length != 1 ||
            args[arg] is! String ||
            (args[arg] as String).trim().isEmpty) {
          throw const FormatException(
            'After restart only navigate_to(route), tap_widget(key) to open a screen and wait_for(key) can precede the exact assertion.',
          );
        }
      }
    }
  }

  static final validId = RegExp(r'^[a-zA-Z0-9_-]{1,48}$');
  final FeatureJson data;
  String get id => data['id'];
  String get brief => data['brief'];
  String? get focus => data['focus'];
  List<String> get references =>
      ((data['references'] as List?) ?? []).cast<String>();
  FeatureJson get visual => data['visual'] ?? <String, dynamic>{};
  FeatureJson get fixture => {
    'cases': data['cases'],
    if (data.containsKey('restoreTheme')) 'restoreTheme': data['restoreTheme'],
  };
  Iterable<FeatureJson> get phases sync* {
    for (final phase in data['cases'] as List) {
      yield phase as FeatureJson;
      if (phase['retry'] case final FeatureJson r) yield r;
    }
  }

  bool get canRepeat =>
      !needsRestart &&
      phases.every(
        (p) =>
            !p.keys.any(const {'settings', 'network', 'mocks'}.contains) &&
            (p['steps'] as List).every((s) => s['tool'] == 'assert_widget'),
      );
}

FeatureJson? _decode(String? text) {
  if (text == null || text.length > 65536) return null;
  try {
    final data = jsonDecode(text);
    return data is FeatureJson ? data : null;
  } on FormatException {
    return null;
  }
}

FeatureJson? _frameStats(String text) => _decode(
  const LineSplitter()
      .convert(text)
      .where((s) => s.startsWith('{'))
      .firstOrNull,
);

FeatureJson frameVerdict(FeatureJson settings, String text) {
  final stats = _frameStats(text);
  final count = stats?['sampleCount'];
  final jank = stats?['jankCount'];
  final percentage = stats?['jankPercentage'];
  final budget = stats?['frameBudgetMs'];
  final ui = stats?['uiOverruns'];
  final raster = stats?['rasterOverruns'];
  final latency = stats?['highLatencyCount'];
  // A frame can overrun both stages. Their union must cover the measured
  // jank count. Long end-to-end latency is a separate measurement.
  if (stats == null ||
      stats['status'] != null ||
      count is! int ||
      count < 1 ||
      count < (settings['minFrames'] ?? 30) ||
      count > _maxFrames ||
      budget is! num ||
      !budget.isFinite ||
      budget <= 0 ||
      percentage is! num ||
      !percentage.isFinite ||
      percentage < 0 ||
      percentage > 100 ||
      jank is! int ||
      jank < 0 ||
      jank > count ||
      (percentage - jank / count * 100).abs() > 0.000001 ||
      ui is! int ||
      ui < 0 ||
      ui > jank ||
      raster is! int ||
      raster < 0 ||
      raster > jank ||
      ui + raster < jank ||
      latency is! int ||
      latency < 0 ||
      latency > count ||
      (stats['note'] is String &&
          stats['note'].contains('window is not visible'))) {
    return {
      'passed': false,
      'incomplete': true,
      'reason': 'Insufficient profile frames or no stage counters.',
    };
  }
  return {
    'passed': percentage <= settings['maxJankPercent'],
    'incomplete': false,
    for (final key in [
      'sampleCount',
      'jankCount',
      'frameBudgetMs',
      'jankPercentage',
      'uiOverruns',
      'rasterOverruns',
      'highLatencyCount',
    ])
      key: ?stats[key],
  };
}

// The app summary exposes lifecycle and stale-code warnings as lines. An
// intentional edit may be stale until reload, never when we run the cases.
String? _appWarning(
  McpAnswer summary, {
  bool allowStale = false,
  required bool profiling,
}) {
  final facts = summary.structured;
  if (summary.isError || facts?['connected'] != true) {
    return 'A connected app is required.';
  }
  final desktop = const {
    'macos',
    'windows',
    'linux',
  }.contains(facts?['platform']);
  for (final line in const LineSplitter().convert(summary.text)) {
    if ((!allowStale && line.startsWith('• Code:')) ||
        line.startsWith('• Device:') ||
        line.startsWith('• Starting:') ||
        line.startsWith('• App inactive:') ||
        (line.startsWith('• App window:') && (!desktop || profiling))) {
      return line.takeFeature(420);
    }
  }
  return null;
}

/// Capture only measurements from the current screen. The session serializes
/// these calls. Refuse to save across a route, device or app instance change.
Future<FeatureJson> captureDesign(FixtureCall call) async {
  FeatureJson refused(String reason) => {'ok': false, 'reason': reason};
  final initial = await call('get_app_summary', {'setup': true});
  final issue = _appWarning(initial, profiling: false);
  if (issue != null) return refused(issue);
  if (initial.structured?['buildMode'] != 'debug') {
    return refused('Design references need a debug app with source tracking.');
  }
  Future<FeatureJson?> identity(String action) async {
    final reply = await call('list_connected_devices', {'writer': action});
    final data = reply.structured;
    if (reply.isError ||
        data == null ||
        data['writer'] != 'writer' ||
        data['instance'] is! String ||
        data['instance'].isEmpty ||
        data['device'] is! String ||
        data['device'].isEmpty) {
      return null;
    }
    return data;
  }

  final before = await identity('acquire');
  if (before == null) return refused('A connected writer session is required.');
  final audit = await call('audit_screen_health', {
    'conventions': true,
    'condition': 'current',
  });
  final data = audit.structured;
  if (audit.isError ||
      data == null ||
      data['restored'] != true ||
      data['incomplete'] != false ||
      data['status'] != 'ok' ||
      data['audited'] != 1 ||
      data['failed'] != 0 ||
      data['skipped'] != 0 ||
      data['loading'] != false ||
      data['truncated'] == true ||
      data['conventions'] is! List) {
    return refused(
      'No complete style sample. Check debug tracking and wait for the screen to settle.',
    );
  }
  final sameViewport = switch (data) {
    {
      'conditions': [{'name': 'current', 'viewport': final String viewport}],
      'conventions': [{'viewport': final String sampleView}],
    } =>
      viewport == sampleView,
    _ => false,
  };
  if (!sameViewport) {
    return refused('Missing or mismatched viewport for the current design.');
  }
  final finalScreen = await call('get_app_summary', {});
  final after = await identity('status');
  if (after == null ||
      after['instance'] != before['instance'] ||
      after['device'] != before['device'] ||
      _appWarning(finalScreen, profiling: false) != null ||
      [
        'device',
        'route',
        'buildMode',
      ].any((k) => initial.structured?[k] != finalScreen.structured?[k])) {
    return refused(
      'The app, route or device changed during capture. Check the current screen.',
    );
  }
  return {'ok': true, 'samples': data['conventions']};
}

/// Keep style measurements and source hints without relaying field content.
FeatureJson? _reference(String key, McpAnswer inspected) {
  final data = _decode(inspected.text);
  final widget = data?['widget'];
  final source = data?['source'];
  final reference = data?['reference'];
  final style = data?['style'];
  if (inspected.isError ||
      data == null ||
      data['error'] != null ||
      widget is! Map ||
      widget['key'] != key ||
      source is! Map ||
      source['loc'] is! String ||
      source['loc'].isEmpty ||
      reference is! Map ||
      reference['calls'] is! List ||
      !(reference['calls'] as List).any(
        (e) =>
            e is Map &&
            e['constructor'] is String &&
            e['constructor'].isNotEmpty &&
            e['example'] is String &&
            e['example'].isNotEmpty,
      )) {
    return null;
  }
  if (style is Map && style['text'] is List) {
    for (final run in (style['text'] as List).whereType<Map>()) {
      run.remove('text');
    }
  }
  return {
    'key': key,
    'source': source,
    'reference': reference,
    if (style is Map) 'style': style,
  };
}

/// Never send readback steps to a target rediscovered through a port alone.
/// Require both the launcher's attestation and an independent writer check.
Future<FeatureJson> restartFeature(
  FeaturePlan plan, {
  required FixtureCall call,
  required Future<Set<String>> Function() tools,
  required FeatureJson Function(McpAnswer answer) project,
  required String root,
  required String instance,
  required String device,
  required String restartDevice,
  bool learn = false,
}) async {
  FeatureJson gap(String reason) => {
    'passed': false,
    'incomplete': true,
    'reason': reason,
  };
  if (!plan.needsRestart) return gap('Missing readback plan.');
  final lease = await call('list_connected_devices', {'writer': 'status'});
  final status = lease.structured;
  if (lease.isError ||
      status?['guardedRelaunch'] != true ||
      status?['writer'] != 'writer' ||
      status?['instance'] != instance ||
      status?['device'] != device) {
    return gap('The original writer or process changed. No restart sent.');
  }
  final launch = await call('launch_app', {
    'project': root,
    'guardInstance': instance,
    'relaunch': true,
  });
  final facts = launch.structured;
  final next = facts?['instance'];
  if (launch.isError ||
      facts?['restarted'] != true ||
      facts?['previousInstance'] != instance ||
      facts?['device'] != restartDevice ||
      next is! String ||
      next.isEmpty ||
      next == instance) {
    return gap(
      'Fresh process unconfirmed. Inspect the app before retrying. ${launch.text.takeFeature(380)}',
    );
  }
  final result = await probeFeature(
    plan.readback,
    call: call,
    tools: tools,
    project: project,
    expectedInstance: next,
    learn: learn,
    expectedDevice: restartDevice,
  );
  return {...result, 'previousInstance': instance, 'restarted': true};
}

/// Findings are leads for the first draft. Never subtract them from the
/// verdict. Only pass fixed categories, numeric facts and source sites.
/// Even a shortened audit example can contain text from the user's screen.
FeatureJson _screenReview(FeatureJson sample) {
  if (sample['incomplete'] == true) return {'complete': false};
  final issues = <FeatureJson>[];
  final scaled = sample['states'] is List;
  final layout = <FeatureJson>[];
  for (final f in (sample['findings'] as List).whereType<Map>()) {
    final atScale = f['state'] == 'largeText';
    final kind = f['kind'];
    final geometric = const {
      'narrowText',
      'textHeight',
      'overflows',
      'clippedElements',
      'crampedScrollables',
      'smallNavigation',
    }.contains(kind);
    if (f['severity'] != 'error' && !(scaled && geometric)) continue;
    final row = {
      for (final key in ['kind', 'count', 'actual', 'minimum']) key: ?f[key],
      if (f['location'] case final String location
          when location.length <= 180 && !location.contains('..'))
        'location': location,
      if (geometric) ..._layoutNumbers(f),
      if (f['severity'] == 'advisory') 'advisory': true,
    };
    if (!atScale) {
      issues.add(row);
    } else if (!issues.any(
      (other) =>
          other.length == row.length &&
          row.entries.every((e) => other[e.key] == e.value),
    )) {
      layout.add(row);
    }
  }
  return {
    'complete': true,
    'audited': sample['audit']['audited'],
    if (issues.isNotEmpty) 'existingIssues': issues.take(5).toList(),
    if (issues.length > 5) 'moreKinds': issues.length - 5,
    if (scaled) 'largeTextChanges': layout.take(5).toList(),
    if (layout.length > 5) 'moreLargeTextKinds': layout.length - 5,
    if (issues.isNotEmpty || layout.isNotEmpty)
      'guidance': [
        'Opening screen before edits. Fix issues within scope, preserving unrelated behavior.',
        if (scaled && layout.isNotEmpty)
          'Check the page behind overlays at 2×.',
        if ([...issues, ...layout].any((row) => row['kind'] == 'narrowText'))
          'Vertical scrolling alone leaves words split. Use local width and scaled type to stack panes or switch a cramped empty state to a labeled icon. Preserve full copy at wider sizes.',
      ].join(' '),
  };
}

// Read only bounded measurements from recognized audit formats. Never
// forward the example itself, which may contain user-entered text.
FeatureJson _layoutNumbers(Map finding) {
  final example = finding['example'];
  if (example is! String) return {};
  final (pattern, fields) = switch (finding['kind']) {
    'narrowText' => (
      r'(\d+) lines in ([\d.]+)dp at ([\d.]+)dp type',
      ['lines', 'widthDp', 'typeDp'],
    ),
    'textHeight' => (
      r'needs ([\d.]+)dp in ([\d.]+)dp height at ([\d.]+)dp wide',
      ['neededDp', 'heightDp', 'widthDp'],
    ),
    'overflows' => (r'overflowed by ([\d.]+)px', ['overflowPx']),
    _ => (null, const <String>[]),
  };
  if (pattern == null) return {};
  final m = RegExp(pattern).firstMatch(example);
  if (m == null) return {};
  return {
    for (final (i, name) in fields.indexed)
      if (num.tryParse(m[i + 1]!) case final num value when value <= 100000)
        name: value,
  };
}

/// Executed inside the session worker. A second shell command cannot change
/// the selected device between an assertion and the corresponding audit.
Future<FeatureJson> probeFeature(
  FeaturePlan plan, {
  required FixtureCall call,
  required Future<Set<String>> Function() tools,
  required FeatureJson Function(McpAnswer answer) project,
  bool prepare = false,
  bool inspectScreen = false,
  bool inspectOpening = false,
  bool learn = false,
  bool reload = false,
  FeatureReopen? reopen,
  String? projectRoot,
  String? expectedInstance,
  String? expectedDevice,
}) async {
  if (reopen != null) {
    reopen.validate(plan);
    if (!prepare &&
        (!reload || expectedInstance == null || expectedDevice == null)) {
      throw const FormatException('Reopen requires a pinned hot reload.');
    }
  }

  Future<FeatureJson> run({bool retry = false}) => _probeOnce(
    plan,
    call: call,
    tools: tools,
    project: project,
    prepare: prepare,
    inspectScreen: inspectScreen,
    inspectOpening: inspectOpening,
    learn: learn,
    reload: reload && !retry,
    projectRoot: projectRoot,
    expectedInstance: expectedInstance,
    expectedDevice: expectedDevice,
    guarded: reopen != null,
    retry: retry ? reopen : null,
  );

  final first = await run();
  if (prepare || reopen == null) return first;
  final trigger = reopenTrigger(plan, first);
  if (trigger == null) return first;
  final clock = Stopwatch()..start();
  // Keep the worker queue occupied throughout. A second client cannot
  // slip a command between the failure and the guarded recheck.
  FeatureJson second;
  try {
    second = await run(retry: true);
  } on Object {
    second = {
      'passed': false,
      'incomplete': true,
      'reason': 'Recheck interrupted. Inspect the target before continuing.',
    };
  }
  final complete =
      second['incomplete'] == false &&
      second['reopened'] == true &&
      second['instance'] == expectedInstance &&
      second['device'] == expectedDevice;
  return {
    ...second,
    if (complete && second['passed'] == true)
      'diagnosis': {
        ...trigger,
        'kind': 'passedAfterReopen',
        'advice':
            'The unchanged code passed after reopening. Check retained State before rewriting initialization.',
      },
    if (!complete) ...{'passed': false, 'incomplete': true},
    'beforeReopen': first,
    'recheck': {
      ...trigger,
      'widgetType': reopen.type,
      'reopened': second['reopened'] == true,
      'transitionFailedStep': ?second['reopenFailedStep'],
      'status': !complete
          ? 'incomplete'
          : second['passed'] == true
          ? 'passed'
          : 'failed',
      'elapsedMs': clock.elapsedMilliseconds,
    },
  };
}

Future<FeatureJson> _probeOnce(
  FeaturePlan plan, {
  required FixtureCall call,
  required Future<Set<String>> Function() tools,
  required FeatureJson Function(McpAnswer answer) project,
  bool prepare = false,
  required bool inspectScreen,
  required bool inspectOpening,
  bool learn = false,
  bool reload = false,
  required bool guarded,
  FeatureReopen? retry,
  String? projectRoot,
  String? expectedInstance,
  String? expectedDevice,
}) async {
  final output = <String, dynamic>{};
  FeatureJson gap(String reason) => {
    ...output,
    'passed': false,
    'incomplete': true,
    'reason': reason,
  };
  final summary = await call('get_app_summary', {'setup': true});
  final facts = summary.structured;
  final perf = plan.data['performance'] as FeatureJson?;
  String? screenProblem(McpAnswer answer, {bool allowStale = false}) {
    final warning = _appWarning(
      answer,
      allowStale: allowStale,
      profiling: perf != null,
    );
    if (warning != null) return warning;
    final now = answer.structured;
    if (now?['device'] != facts?['device'] ||
        now?['buildMode'] != facts?['buildMode']) {
      return 'The target changed during verification.';
    }
    return null;
  }

  final warning = screenProblem(summary, allowStale: reload && !prepare);
  if (warning != null) return gap(warning);
  output['app'] = {...?facts}..remove('text');
  // Older servers expose dimensions in the summary line alone. Keep only
  // the two numbers. Never forward summary text, field values or logs.
  if (prepare && output['app']['viewport'] == null) {
    final match = RegExp(
      r'^• Viewport: ([1-9]\d{1,3}x[1-9]\d{1,3})(?: |$)',
      multiLine: true,
    ).firstMatch(summary.text);
    if (match != null) output['app']['viewport'] = match[1];
  }
  final available = await tools();
  final requiredTools = {
    'list_connected_devices',
    'execute_action_chain',
    'get_errors',
    'audit_screen_health',
    if (plan.references.isNotEmpty || plan.visual['pairs'] != null) ...[
      'inspect_widget',
      'assert_widget',
    ],
    if (reload) 'hot_reload',
    if (guarded) ...['assert_widget', 'tap_widget', 'wait_for'],
    if (plan.needsRestart) ...[
      'launch_app',
      for (final phase in plan.readback.phases)
        for (final step in phase['steps'] as List) step['tool'] as String,
    ],
    if (perf != null) 'profile_frame_budget',
    for (final phase in plan.phases) ...[
      if (phase['settings'] != null) 'set_app_settings',
      if (phase['network'] != null) 'simulate_network',
      if (phase['mocks'] != null) 'mock_http_response',
      for (final step in phase['steps'] as List) step['tool'] as String,
    ],
  };
  final missing = requiredTools.difference(available);
  if (missing.isNotEmpty) return gap('Missing tools: ${missing.join(", ")}.');
  if (perf != null && facts?['buildMode'] != 'profile') {
    return gap(
      'Frame budgets need a profile build on a representative target.',
    );
  }
  final lease = await call('list_connected_devices', {'writer': 'acquire'});
  if (lease.isError) return gap(lease.text);
  final instance = lease.structured?['instance'];
  final device = lease.structured?['device'];
  if (instance is! String ||
      instance.isEmpty ||
      device is! String ||
      lease.structured?['writer'] != 'writer' ||
      (expectedInstance != null &&
          (instance != expectedInstance || device != expectedDevice))) {
    return gap(
      'The writer target changed or lacks a session identity. Reconnect before continuing.',
    );
  }
  output['instance'] = instance;
  output['device'] = device;
  final invoke = call;
  call = (name, args) async {
    // A VM can disappear even while the worker holds the request queue.
    // Refuse to send an edit, cleanup or evidence request to a replacement.
    final check = await invoke('list_connected_devices', {'writer': 'status'});
    if (check.isError ||
        check.structured?['instance'] != instance ||
        check.structured?['device'] != device ||
        check.structured?['writer'] != 'writer') {
      throw StateError('The target changed during verification.');
    }
    return invoke(name, args);
  };

  if (prepare) {
    if (plan.needsRestart) {
      if (projectRoot == null || lease.structured?['guardedRelaunch'] != true) {
        return gap('Rebuild the server for guarded process restarts.');
      }
      final check = await call('launch_app', {
        'project': projectRoot,
        'guardInstance': instance,
      });
      final target = check.structured?['device'];
      if (check.isError ||
          check.structured?['ready'] != true ||
          check.structured?['instance'] != instance ||
          target is! String ||
          target.isEmpty) {
        return gap('Restart unavailable. ${check.text.takeFeature(400)}');
      }
      output['restartDevice'] = target;
    }
    final refs = <FeatureJson>[];
    final missingReferences = <String>[];
    for (final key in plan.references) {
      final located = await call('assert_widget', {
        'key': key,
        'visibility': 'visible',
      });
      if (located.isError || located.structured?['passed'] != true) {
        missingReferences.add(key);
        continue;
      }
      final inspected = await call('inspect_widget', {
        'key': key,
        'reference': true,
      });
      if (inspected.isError) return gap('Cannot inspect reference "$key".');
      final reference = _reference(key, inspected);
      if (reference == null) {
        return gap(
          'Check the key and debug creation site for reference "$key".',
        );
      }
      refs.add(reference);
    }
    if (missingReferences.isNotEmpty) {
      output['missingReferences'] = missingReferences;
      return gap(
        'References must be visible before editing. Could not verify: ${missingReferences.join(", ")}. '
        'Open the intended screen first. For new controls, use case steps and assertions instead of references.',
      );
    }
    if (learn || inspectScreen) {
      // Reuse the style sample. Preflight measures just the current screen,
      // without typing, running case steps, resizing or taking a preview.
      // Exercise only an explicitly requested scale before a sheet or
      // navigation can obscure the underlying page. Verification-only runs
      // and preflight must not perturb the opening layout or error history.
      final scaled =
          inspectScreen &&
          inspectOpening &&
          plan.reviewStates.contains('largeText');
      final sample = await visualReview(
        {
          if (learn) 'viewports': ?plan.visual['viewports'],
          if (inspectScreen) 'failOn': ?plan.visual['failOn'],
          if (scaled) ...{
            'states': ['largeText'],
            'preview': false,
          },
        },
        (name, args) async => project(await call(name, args)),
        learn: learn,
      );
      if (scaled && sample['incomplete'] == true) {
        return gap(
          'Opening text-scale audit incomplete. Check restoration and the viewport before editing.',
        );
      }
      if (learn && sample['incomplete'] == true) {
        return gap(
          'Reference audit incomplete. Check the original window and connection before editing.',
        );
      }
      if (learn) output['samples'] = sample['samples'];
      if (inspectScreen) output['screenReview'] = _screenReview(sample);
    }
    return {
      ...output,
      'references': refs,
      'ready': true,
      if (guarded) 'reopenSupported': true,
    };
  }

  if (retry != null) {
    if (facts?['errorCount'] != 0)
      return gap('New errors before reopen. Inspect the app.');
    final steps = retry.steps;
    final transition = await call('execute_action_chain', {'steps': steps});
    if (transition.isError || !_confirmedChain(transition, steps.length)) {
      final failed = transition.structured?['failedStep'];
      var where = '';
      if (failed is int && failed >= 1 && failed <= steps.length) {
        output['reopenFailedStep'] = failed;
        where = ' at step $failed (${steps[failed - 1]['tool']})';
      }
      return gap(
        'Could not confirm closing and reopening the screen$where. Inspect the app before retrying.',
      );
    }
    output['reopened'] = true;
  }

  if (reload) {
    final result = await call('hot_reload', {});
    if (result.isError) {
      return gap(
        'Reload failed. Inspect the build before continuing. ${result.text.takeFeature(800)}',
      );
    }
  }
  if (perf != null) {
    final reset = await call('profile_frame_budget', {'reset': true});
    final window = _frameStats(reset.text);
    if (reset.isError ||
        window?['sampleCount'] != 0 ||
        window?['status'] != 'no_frames_recorded') {
      return gap('Frame counters could not be reset.');
    }
  }
  // Reuse the fixture's mandatory preflight. This confirms hot reload before
  // dispatching even the first setup action, without a second summary call.
  String? blocked;
  Future<FeatureJson> measure(String name, FeatureJson args) async =>
      project(await call(name, args));
  final checkpoints = plan.checkpoints.isEmpty
      ? null
      : _Checkpoints(plan, measure, learn);
  final execution = await runFixture(
    plan.fixture,
    checkpoint: checkpoints?.observe,
    tools: tools,
    call: (tool, args) async {
      final answer = await call(tool, args);
      if (guarded &&
          tool == 'execute_action_chain' &&
          !_confirmedChain(answer, (args['steps'] as List).length)) {
        blocked = 'Case steps unconfirmed. Inspect the app before retrying.';
        return McpAnswer(true, blocked!, []);
      }
      if (tool == 'get_app_summary') {
        blocked = screenProblem(answer);
        if (retry != null && answer.structured?['errorCount'] != 0) {
          blocked ??= 'New errors while reopening. Inspect the app.';
        }
        if (blocked != null) return McpAnswer(true, blocked!, []);
      }
      return answer;
    },
  );
  if (blocked != null) return gap(blocked!);
  final cases = execution.structured;
  final artifacts = <dynamic>[];
  if (execution.images.isNotEmpty) {
    artifacts.addAll(project(execution)['artifacts'] ?? []);
  }
  output['cases'] = {...?cases}..remove('text');
  if (artifacts.isNotEmpty) output['artifacts'] = artifacts;
  final phases = cases?['phases'];
  if (checkpoints != null) output['visual'] = checkpoints.merge();
  if (cases == null ||
      phases is! List ||
      phases.isEmpty ||
      cases['cleanupFailures'] is! List ||
      (cases['cleanupFailures'] as List).isNotEmpty) {
    return gap(
      'Unconfirmed setup, execution or cleanup. ${execution.text.takeFeature(640)}',
    );
  }
  if (checkpoints?.incomplete == true) {
    return gap(
      'Checkpoint incomplete at ${phases.last['name']}. Check the screen marker, layout and restoration before continuing.',
    );
  }
  final passed =
      !execution.isError &&
      cases['passed'] == true &&
      cases['completed'] == plan.phases.length;
  if (!passed) {
    final last = phases.last;
    if (last is! Map ||
        last['failedStep'] is! int ||
        last['status'] == 'unavailable' ||
        last['status'] == 'refused') {
      return gap(
        'Case outcome uncertain. Inspect the app before retrying. ${execution.text.takeFeature(640)}',
      );
    }
    output['failure'] = execution.text.takeFeature(800);
    final kind = last['failureKind'];
    if (assertionAdvice[kind] case final advice?) {
      output['diagnosis'] = {
        'kind': kind,
        'case': last['name'],
        'failedStep': last['failedStep'],
        'advice': advice,
      };
      // An unresolved loading state must never prompt a source rewrite,
      // a second submit, or the optional screen transition.
      if (kind == 'loading') return gap(advice);
    }
  }
  if (perf != null) {
    final frames = await call('profile_frame_budget', {});
    if (frames.isError) return gap('Frame profile unavailable.');
    final stats = frameVerdict(perf, frames.text);
    output['performance'] = stats;
    if (stats['incomplete'] == true) return gap('Frame sample incomplete.');
  }
  final FeatureJson review;
  if (checkpoints != null && (checkpoints.finalReview != null || !passed)) {
    review = checkpoints.merge();
  } else {
    final finalScreen = await visualReview(
      plan.reviewSpec,
      measure,
      learn: learn,
    );
    review = checkpoints?.merge(finalScreen) ?? finalScreen;
  }
  includePhaseReviews(
    review,
    phases,
    failOn: plan.visual['failOn'] as List? ?? const [],
  );
  output['visual'] = review;
  final errors = await call('get_errors', {});
  final health = errors.structured;
  final entries = health?['errors'];
  if (errors.isError ||
      health == null ||
      entries is! List ||
      (health['status'] != null && health['status'] != 'ok') ||
      health['count'] != entries.length ||
      health['hasErrors'] != entries.isNotEmpty ||
      entries.any(
        (e) =>
            e is! Map ||
            e['beforeReload'] is! bool ||
            e['message'] is! String ||
            e['kind'] is! String,
      )) {
    return gap('Error check unavailable.');
  }
  final actual = entries
      .cast<Map>()
      .where((e) => e['beforeReload'] != true)
      .toList();
  output['errors'] = actual.take(8).toList();
  final after = await call('get_app_summary', {});
  final endWarning = screenProblem(after);
  if (endWarning != null) return gap(endWarning);
  final finalCount = after.structured?['errorCount'];
  if (finalCount is! int || finalCount < 0 || finalCount > actual.length) {
    return gap(
      'Error evidence changed during verification. Inspect get_errors again.',
    );
  }
  if (review['incomplete'] != false) return gap('Visual evidence incomplete.');
  return {
    ...output,
    'passed':
        passed &&
        review['passed'] == true &&
        actual.isEmpty &&
        (perf == null || output['performance']['passed'] == true),
    'incomplete': false,
  };
}

extension FeatureBound on String {
  String takeFeature(int max) => length <= max ? this : '${substring(0, max)}…';
}
