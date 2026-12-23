part of 'feature_probe.dart';

/// A caller-selected way to leave and return to a disposable screen.
/// Never derive tap targets from the app, feature plan or agent response.
class FeatureReopen {
  FeatureReopen._(this.type, this.close, this.open);
  final String type, close, open;
  factory FeatureReopen(FeatureJson value) {
    final type = value['type'], close = value['close'], open = value['open'];
    bool selector(Object? s) =>
        s is String &&
        s.trim().isNotEmpty &&
        s.length <= 200 &&
        !s.contains('\u0000');
    if (value.length != 3 ||
        type is! String ||
        !RegExp(r'^[a-zA-Z_][a-zA-Z0-9_]{0,127}$').hasMatch(type) ||
        !selector(close) ||
        !selector(open) ||
        close.trim() == open.trim()) {
      throw const FormatException(
        'Use a widget type and distinct close and open keys in the reopen file.',
      );
    }
    return FeatureReopen._(type, close, open);
  }

  FeatureJson get data => {'type': type, 'close': close, 'open': open};

  bool matches(List<FeatureJson> hints) => hints.any(
    (hint) => hint['hook'] == 'initState' && hint['widgetType'] == type,
  );

  static bool supports(FeaturePlan plan) =>
      !plan.needsRestart &&
      !plan.data.containsKey('performance') &&
      plan.phases.every(
        (p) => p.keys.every((k) => k == 'name' || k == 'steps'),
      );

  void validate(FeaturePlan plan) {
    if (!supports(plan)) {
      throw const FormatException(
        'Reopening needs simple cases without setup, retries, per-case review or restart. Visual checkpoints are supported.',
      );
    }
  }

  // Require a single matching screen before closing, its disappearance,
  // and the same type on return. A type count does not prove State identity.
  List<FeatureJson> get steps {
    FeatureJson count(int n) => {
      'tool': 'assert_widget',
      'arguments': {'type': type, 'count': n},
    };
    FeatureJson tap(String key) => {
      'tool': 'tap_widget',
      'arguments': {'key': key},
    };
    FeatureJson ready(String key) => {
      'tool': 'wait_for',
      'arguments': {'key': key, 'visibility': 'actionable'},
    };
    return [
      count(1),
      ready(close),
      tap(close),
      ready(open),
      count(0),
      tap(open),
      ready(close),
      count(1),
    ];
  }
}

// A failedStep alone may also describe refused or truncated commands.
bool _confirmedChain(McpAnswer answer, int length) {
  final v = answer.structured;
  if (v == null || v['totalSteps'] != length || v['status'] != null)
    return false;
  final failed = v['failedStep'];
  if (answer.isError) {
    return v['passed'] == false &&
        failed is int &&
        failed > 0 &&
        failed <= length &&
        v['completedSteps'] == failed - 1;
  }
  return v['passed'] == true && failed == null && v['completedSteps'] == length;
}

/// Only a confirmed assertion after reads and local text entry is eligible.
/// Keep the original case names and 1-based step numbers in both reports.
FeatureJson? reopenTrigger(FeaturePlan plan, FeatureJson result) {
  final cases = result['cases'],
      visual = result['visual'],
      errors = result['errors'];
  if (!FeatureReopen.supports(plan) ||
      result['passed'] != false ||
      result['incomplete'] != false ||
      errors is! List ||
      errors.isNotEmpty ||
      cases is! Map ||
      cases['passed'] != false ||
      cases['cleanupFailures'] is! List ||
      (cases['cleanupFailures'] as List).isNotEmpty ||
      visual is! Map ||
      visual['incomplete'] != false)
    return null;
  final screens = visual['checkpoints'];
  if (screens != null &&
      (screens is! List ||
          screens.any(
            (s) => s is! Map || s['passed'] != true || s['incomplete'] != false,
          )))
    return null;
  // A partial checkpoint review lacks a final screen, so its overall
  // verdict alone cannot tell whether the observed screens passed.
  if (screens == null && visual['passed'] != true) return null;
  final findings = visual['findings'];
  if (findings is! List ||
      findings.any((f) => f is! Map || f['severity'] != 'advisory'))
    return null;
  final phases = cases['phases'], completed = cases['completed'];
  final planned = plan.phases.toList();
  if (completed is! int ||
      completed < 0 ||
      completed >= planned.length ||
      cases['total'] != planned.length ||
      phases is! List ||
      phases.length != completed + 1)
    return null;
  final anchors = plan.checkpoints;
  if (anchors.isNotEmpty) {
    final observed = planned
        .take(completed)
        .map((p) => p['name'])
        .where(anchors.containsKey)
        .toList();
    if (screens is! List || screens.length != observed.length) return null;
    for (var i = 0; i < observed.length; i++) {
      if (screens[i]['phase'] != observed[i]) return null;
    }
  } else if (screens != null) {
    return null;
  }
  for (var i = 0; i <= completed; i++) {
    final phase = phases[i];
    final expected = planned[i];
    if (phase is! Map ||
        phase['name'] != expected['name'] ||
        phase['passed'] != (i < completed) ||
        phase.containsKey('status') ||
        (phase.containsKey('failureKind') &&
            !const {
              'enabledMismatch',
              'valueMismatch',
              'countMismatch',
              'notFound',
              'textNotVisible',
            }.contains(phase['failureKind'])) ||
        (i < completed && phase.containsKey('failedStep')))
      return null;
    final steps = expected['steps'] as List;
    final stop = i == completed ? phase['failedStep'] : steps.length;
    if (stop is! int ||
        stop < 1 ||
        stop > steps.length ||
        steps[stop - 1]['tool'] != 'assert_widget' ||
        steps
            .take(stop)
            .any(
              (s) => !const {
                'assert_widget',
                'wait_for',
                'enter_text',
              }.contains(s['tool']),
            ))
      return null;
  }
  return {'case': phases.last['name'], 'failedStep': phases.last['failedStep']};
}
