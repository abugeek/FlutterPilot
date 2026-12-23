import 'dart:convert';

import 'feature_agents.dart';
import 'feature_probe.dart';
import 'feature_store.dart';
import 'project_intelligence.dart';
import 'learned_design.dart';

String _shortString(dynamic value, String field, int max) {
  if (value is! String || value.trim().isEmpty || value.length > max) {
    throw FormatException('Use 1–$max characters for $field.');
  }
  return value;
}

FeatureJson _action(dynamic step, {required bool reading}) {
  switch (step) {
    case {'tap': final String key} when step.length == 1:
      return {
        'tool': 'tap_widget',
        'arguments': {'key': _shortString(key, 'tap', 200)},
      };
    case {'wait': final String key} when step.length == 1:
      return {
        'tool': 'wait_for',
        'arguments': {'key': _shortString(key, 'wait', 200)},
      };
    case {'route': final String route} when step.length == 1:
      return {
        'tool': 'navigate_to',
        'arguments': {'route': _shortString(route, 'route', 500)},
      };
    case {'enter': final String key, 'text': final String text}
        when !reading && step.length == 2 && text.length <= 2000:
      return {
        'tool': 'enter_text',
        'arguments': {'key': _shortString(key, 'enter', 200), 'text': text},
      };
    default:
      throw FormatException(
        reading
            ? 'Use only route, wait or tap to reopen an existing record.'
            : 'Use tap, route, wait or enter with text. No other arguments.',
      );
  }
}

/// Convert a small acceptance contract into ordinary feature plans. The
/// assertion is generated once for both sides of the process boundary.
FeaturePlan compileCriteria(FeatureJson description) {
  const fields = {'id', 'brief', 'focus', 'references', 'visual', 'criteria'};
  if (!description.keys.every(fields.contains)) {
    throw const FormatException(
      'Use id, brief, criteria and optional focus, references, visual.',
    );
  }
  final criteria = description['criteria'];
  if (criteria is! List || criteria.isEmpty || criteria.length > 12) {
    throw const FormatException('Specify 1–12 criteria.');
  }
  final cases = <FeatureJson>[];
  final readback = <FeatureJson>[];
  for (final c in criteria) {
    if (c is! FeatureJson ||
        !c.keys.every(const {'name', 'actions', 'expect', 'reopen'}.contains)) {
      throw const FormatException(
        'Use name, actions, expect and optional reopen per criterion.',
      );
    }
    final name = _shortString(c['name'], 'criterion name', 96);
    final expected = c['expect'];
    if (expected is! FeatureJson || expected.length != 2) {
      throw const FormatException('Use an expect object with a key and text.');
    }
    final key = _shortString(expected['key'], 'expected key', 200);
    final text = _shortString(expected['text'], 'expected text', 2000);
    FeatureJson phase(dynamic actions, {required bool reading}) {
      if (actions is! List || actions.length > 30) {
        throw const FormatException('Use an array of at most 30 actions.');
      }
      final steps = [for (final a in actions) _action(a, reading: reading)];
      if (steps.isEmpty ||
          steps.last['tool'] != 'wait_for' ||
          steps.last['arguments']['key'] != key) {
        steps.add({
          'tool': 'wait_for',
          'arguments': {'key': key},
        });
      }
      steps.add({
        'tool': 'assert_widget',
        'arguments': {'key': key, 'text': text, 'exact': true},
      });
      return {'name': name, 'steps': steps};
    }

    cases.add(phase(c['actions'], reading: false));
    if (c['reopen'] != null) {
      readback.add(phase(c['reopen'], reading: true));
    }
  }
  return FeaturePlan({
    for (final entry in description.entries)
      if (entry.key != 'criteria') entry.key: entry.value,
    'cases': cases,
    if (readback.isNotEmpty) 'afterRestart': readback,
  });
}

/// A supplied criteria list never incurs an adapter call. Only a trusted
/// planner explicitly selected by the user can fill in missing criteria.
Future<FeaturePlan> generatePlan(
  FeatureJson brief,
  FeatureStore store, {
  FeatureTeam? team,
  bool useDesignMemory = true,
  required Duration timeout,
}) async {
  if (brief.containsKey('criteria')) return compileCriteria(brief);
  if (team == null || !team.commands.containsKey('planner')) {
    throw const FormatException(
      'Provide criteria or select a trusted planner with --team.',
    );
  }
  // Validate the operator-controlled metadata before starting a program.
  compileCriteria({
    ...brief,
    'criteria': [
      {
        'name': 'validation',
        'actions': [],
        'expect': {'key': 'check', 'text': 'value'},
      },
    ],
  });
  final focus = brief['focus'] as String?;
  final before = sourceRevision(store.root);
  final intelligence = await projectIntelligence(
    store.root,
    focus: focus,
    designSpec: brief['visual']?['designSpec'],
  );
  final design = !useDesignMemory
      ? ProjectDesign(focus)
      : DesignMemory(
          store,
        ).available(focus: focus, spec: brief['visual']?['designSpec']);
  final reply = await team.ask(store.root, 'planner', {
    ...brief,
    'context': intelligence,
    if (design.active) 'designMemory': design.summary,
    'knowledge': (store.memory(focus: focus)['notes'] as List)
        .where((n) => n['stale'] == false)
        .take(8)
        .toList(),
  }, timeout);
  if (!sameSources(before, sourceRevision(store.root))) {
    throw StateError(
      'App sources changed while planning. Inspect the worktree before continuing.',
    );
  }
  if (reply.length != 1 || !reply.containsKey('criteria')) {
    throw const FormatException('Planner must return only criteria.');
  }
  return compileCriteria({...brief, 'criteria': reply['criteria']});
}

List<int> planBytes(FeaturePlan plan) {
  final bytes = utf8.encode(
    '${const JsonEncoder.withIndent('  ').convert(plan.data)}\n',
  );
  if (bytes.length > 1024 * 1024) {
    throw const FormatException(
      'Generated plan exceeds 1 MiB. Split the criteria.',
    );
  }
  return bytes;
}
