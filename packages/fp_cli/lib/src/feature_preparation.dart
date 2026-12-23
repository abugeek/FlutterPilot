import 'dart:io';

import 'feature_checks.dart';
import 'feature_probe.dart';
import 'feature_store.dart';
import 'visual_review.dart';

const fieldGuidance =
    'Keep fields named when empty, filled, whitespace-only or cleared. '
    'Use InputDecoration.labelText or associated Semantics. '
    'A hint or adjacent caption alone can disappear.';

/// Describe what the initial implementation must handle using only structural
/// facts. No test inputs, response bodies, source snippets or expected text.
class FeaturePreparation {
  FeaturePreparation._(this.advice, this.context);
  final FeatureJson advice;
  final FeatureJson context;

  static FeaturePreparation build(
    Directory root,
    FeaturePlan plan,
    FeatureJson index, {
    Map? app,
    FeatureJson? screenReview,
  }) {
    final viewport = RegExp(
      r'^([1-9]\d{1,3})x([1-9]\d{1,3})$',
    ).firstMatch(app?['viewport'] is String ? app!['viewport'] : '');
    final width =
        smallestReviewWidth(plan.visual) ??
        (viewport == null ? null : int.parse(viewport[1]!));
    final height = viewport == null ? null : int.parse(viewport[2]!);
    final keyboard = app?['keyboard'];
    final top = keyboard is Map ? keyboard['top'] : null;
    final availableHeight =
        top is num &&
            top.isFinite &&
            top > 0 &&
            top < (height ?? 10000) &&
            plan.visual['viewports'] == null
        ? top.floor()
        : null;
    final source = _inspect(root, index, plan, width, availableHeight);
    final kinds = <String>{...?source['surfaces']?.cast<String>()};
    final text = plan.exercisesTextFields;
    if (text) kinds.add('form');
    final brief = plan.brief.toLowerCase();
    for (final entry in _triggers.entries) {
      if (entry.value.hasMatch(brief)) kinds.add(entry.key);
    }
    final flow = <String>[];
    final requested = plan.reviewStates;
    for (final phase in plan.phases) {
      final sequence = <String>[];
      void add(String event) {
        if (sequence.lastOrNull != event) sequence.add(event);
      }

      if (phase.containsKey('network') || phase.containsKey('mocks')) {
        kinds.add('async');
        add('network setup');
      }
      for (final step in phase['steps'] as List) {
        final args = step['arguments'] as Map;
        switch (step['tool']) {
          case 'navigate_to':
            kinds.add('navigation');
            add('navigate');
          case 'press_key':
            if (args['key'] == 'back') kinds.add('navigation');
            add('key');
          case 'wait_for':
            if (args.containsKey('route')) kinds.add('navigation');
            if (args.containsKey('state')) kinds.add('async');
            add('wait');
          case 'enter_text':
            add('edit');
          case 'fill_form':
            add('fill');
          case 'tap_widget':
            add('tap');
          case 'scroll_into_view':
            kinds.add('list');
            add('scroll');
          case 'toggle_checkbox':
            add('toggle');
          case 'gesture_widget':
            add('gesture');
          case 'assert_widget':
            add(switch (args['enabled']) {
              true => 'enabled',
              false => 'disabled',
              _ => args.containsKey('count') ? 'count' : 'check',
            });
        }
      }
      flow.add(
        sequence.length <= 6
            ? sequence.join(' → ')
            : [...sequence.take(4), '…', sequence.last].join(' → '),
      );
    }
    final hints = <String>[
      for (final k in kinds)
        if (_guidance.containsKey(k)) _guidance[k]!,
      if (requested.contains('largeText'))
        'Allow labels to wrap at 2× and keep actions reachable.',
      if (text || requested.any((s) => s.toLowerCase().contains('keyboard')))
        'Check the focused field and submit action above the keyboard. Account for insets once.',
      if (plan.needsRestart)
        'Separate persisted values from transient controllers. Reopen without resubmitting.',
    ];
    return FeaturePreparation._({
      if (kinds.isNotEmpty) 'surfaces': kinds.toList(),
      'transitions': flow,
      if (requested.isNotEmpty) 'reviewStates': requested.toList(),
      if (width != null) 'reviewWidthDp': width,
      if (top is num &&
          top.isFinite &&
          top > 0 &&
          (height == null || top < height))
        'currentKeyboardTopDp': top,
      'screenReview': ?screenReview,
      'actionRisks': ?source['actions'],
      if (source['predictions'] != null)
        'existingLayoutRisks': source['predictions'],
      if (source['unavailable'] != null)
        'sourceUnavailable': source['unavailable'],
      if (hints.isNotEmpty) 'beforeCoding': hints,
    }, _select(index, kinds));
  }

  static final _triggers = {
    'dialog': RegExp(r'\b(dialogs?|modals?|bottom sheets?)\b'),
    'list': RegExp(r'\b(lists?|feeds?|lazy rows?)\b'),
    'grid': RegExp(r'\bgrids?\b'),
    'navigation': RegExp(
      r'\b(navigate|navigation|routes?|deep links?|tabs?)\b',
    ),
    'async': RegExp(
      r'\b(async|fetch|loading|network|retry|offline|pagination)\b',
    ),
    'filter': RegExp(r'\b(search|filter|filtering|filters)\b'),
  };

  static const _guidance = {
    'dialog':
        'Bound scrollable content inside dialogs. Keep LayoutBuilder outside AlertDialog intrinsic sizing. Check the page underneath.',
    'list':
        'Use lazy rows for long lists. Preserve item identity across reordering and bound nested scrollables.',
    'grid':
        'Derive columns and tile height from local constraints and scaled captions. Preserve tile keys.',
    'navigation':
        'Check route arguments, back behavior and restoration of the previous screen.',
    'async':
        'Cover loading, empty, error, retry and data. Ignore stale completions after disposal or a newer request.',
    'filter':
        'Keep original identities through filtering. Handle no matches and restore the original order on clear.',
  };

  static FeatureJson _inspect(
    Directory root,
    FeatureJson index,
    FeaturePlan plan,
    int? width,
    int? availableHeight,
  ) {
    final focus = index['impact']?['focus'];
    if (focus is! List || focus.length != 1) return {};
    final path = focus.single as String;
    if (!path.startsWith('lib/')) return {};
    try {
      final source = checkedFile(root, path, source: true);
      if (!source.existsSync() || source.lengthSync() > 256 * 1024) {
        return {'unavailable': 'Focus missing or larger than 256 KiB.'};
      }
      final manifest = checkedFile(root, 'pubspec.yaml');
      return inspectFeatureSource(
        path,
        source.readAsStringSync(),
        width: width,
        availableHeight: availableHeight,
        features: manifest.existsSync() && manifest.lengthSync() <= 256 * 1024
            ? appLanguageFeatures(manifest.readAsStringSync())
            : null,
        designSpec: plan.visual['designSpec'],
      );
    } on FileSystemException {
      return {'unavailable': 'Could not read focus.'};
    } on FormatException {
      return {'unavailable': 'Invalid focus path or encoding.'};
    }
  }

  // Keep exact references for repeated roles, nearby components and named
  // tokens. Global impact and change lists still drive the full quality gates.
  static FeatureJson _select(FeatureJson index, Set<String> kinds) {
    final arch = index['architecture'] as Map;
    final design = index['design'] as Map;
    final impact = index['impact'] as Map;
    final navigation = kinds.contains('navigation');
    final local = impact.containsKey('focus');
    final relevant = [
      if (kinds.contains('form'))
        RegExp('field|input|button|form', caseSensitive: false),
      if (kinds.contains('grid') || kinds.contains('list'))
        RegExp('tile|item|card|row|grid|list', caseSensitive: false),
      if (kinds.contains('dialog'))
        RegExp('dialog|sheet', caseSensitive: false),
      if (navigation) RegExp('route|tab|nav', caseSensitive: false),
    ];
    bool matches(Map c) => relevant.any((r) => r.hasMatch(c['name']));
    final candidates = (design['components'] as List)
        .whereType<Map>()
        .where((c) => !local || c.containsKey('scope') || matches(c))
        .take(local ? 3 : 5);
    // The full index still contains the use graph. Here a role plus its
    // closest source site is enough for the agent to follow.
    List references(Object? facts) => [
      for (final f in (facts as List).whereType<Map>().take(3))
        {
          'name': f['name'],
          if (f['examples'] case [final String at, ...]) 'at': at,
        },
    ];
    return {
      'architecture': {
        if (!local) 'entrypoints': arch['entrypoints'],
        'state': references(arch['state']),
        'statePatterns': arch['statePatterns'],
        if (navigation) ...{
          'navigation': references(arch['navigation']),
          'routes': (arch['routes'] as List).take(4).toList(),
        },
      },
      'design': {
        if (design['libraries'] != null)
          'libraries': references(design['libraries']),
        'themes': references(design['themes']),
        'conventions': ?design['conventions'],
        if (candidates.isNotEmpty)
          'components': [
            for (final component in candidates)
              {
                'name': component['name'],
                'at': component['at'],
                if (component['examples'] case [final String first, ...])
                  'examples': [first],
              },
          ],
        if ((design['tokens'] as List).isNotEmpty)
          'tokens': [
            for (final token in (design['tokens'] as List).take(local ? 5 : 8))
              {
                for (final k in ['name', 'at', 'value']) k: ?token[k],
              },
          ],
        if (!design.containsKey('conventions') && !local)
          'observed': design['observed'],
      },
      'impact': {
        'focus': ?impact['focus'],
        if (navigation) 'routes': impact['routes'],
        'unknown': impact['unknown'],
      },
      'partial': index['partial'],
      'warnings': index['warnings'],
    };
  }
}
