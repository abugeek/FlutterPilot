import 'dart:convert';

import 'package:crypto/crypto.dart';

part 'review_states.dart';

typedef _Json = Map<String, dynamic>;
typedef _Call = Future<_Json> Function(String, _Json);

const _checks = {
  'typography':
      'Reuse the reference TextTheme and its weight, tracking and line height for the same text role.',
  'padding':
      'Match the reference EdgeInsets in left, top, right, bottom order. Keep border widths separate.',
  'fill': 'Use the reference ColorScheme role in this theme and control state.',
  'radius':
      'Reuse the reference shape and corner radii in the component theme.',
  'size':
      'Compare parent constraints and minimumSize before changing the component. Check a narrow screen again.',
};

const _defaultChecks = ['typography', 'padding'];
final _color = RegExp(r'^#(?:[a-fA-F0-9]{6}|[a-fA-F0-9]{8})$');
final _dimensions = RegExp(r'^([1-9]\d{1,3})x([1-9]\d{1,3})$');
const _presets = {
  'phone': '390x844',
  'mobile_portrait': '390x844',
  'mobile_landscape': '844x390',
  'tablet': '768x1024',
  'desktop': '1280x800',
};

/// Use the same widths for draft checks as for the live review.
int? smallestReviewWidth(_Json visual) {
  int? narrowest;
  for (final view in visual['viewports'] as List? ?? const []) {
    final width = int.parse(
      _dimensions.firstMatch(_presets[view] ?? view)![1]!,
    );
    if (narrowest == null || width < narrowest) narrowest = width;
  }
  return narrowest;
}

void _require(bool condition, String message) {
  if (!condition) throw FormatException(message);
}

// Keep this validation in sync with fp_server design_review.dart. Both entry points must
// reject invalid rules before a tool changes the app's viewport.
void _validateComposition(Object? rules) {
  if (rules is! List || rules.isEmpty || rules.length > 8) {
    throw const FormatException('Specify 1–8 designSpec.composition rules.');
  }
  for (final rule in rules) {
    if (rule is! Map ||
        !rule.keys.every(const {'keys', 'check', 'dp', 'at'}.contains) ||
        !const {
          'start',
          'top',
          'gapX',
          'gapY',
          'maxWidth',
          'hierarchy',
          'fieldPair',
          'summaryRows',
          'sectionStack',
          'emptyState',
          'primaryAction',
        }.contains(rule['check'])) {
      throw const FormatException(
        'Use start, top, gapX, gapY, maxWidth, hierarchy, fieldPair, summaryRows, sectionStack, emptyState or primaryAction with keys.',
      );
    }
    if (rule.containsKey('at') &&
        (rule['at'] is! String || (rule['at'] as String).isEmpty)) {
      throw const FormatException('Use an exact viewports entry for at.');
    }
    final keys = rule['keys'];
    final check = rule['check'];
    final summary = check == 'summaryRows';
    final sections = check == 'sectionStack';
    final count = check == 'maxWidth' || check == 'primaryAction' ? 1 : 2;
    if (keys is! List ||
        (summary || sections
            ? keys.length < (sections ? 4 : 6) ||
                  keys.length > 12 ||
                  keys.length.isOdd
            : keys.length != count) ||
        keys.toSet().length != keys.length ||
        keys.any(
          (k) =>
              k is! String ||
              k.trim() != k ||
              k.isEmpty ||
              k.length > 160 ||
              RegExp(r'[\x00-\x1f]').hasMatch(k),
        )) {
      throw FormatException(
        sections
            ? 'sectionStack needs 2–6 distinct heading and body key pairs in reading order.'
            : summary
            ? 'summaryRows needs 3–6 pairs of distinct label and value keys in row order.'
            : '$check needs $count distinct explicit widget key(s).',
      );
    }
    final dp = rule['dp'];
    if (const {'gapX', 'gapY', 'maxWidth'}.contains(check)) {
      if (dp is! num ||
          !dp.isFinite ||
          dp < 0 ||
          (check == 'maxWidth' && dp == 0)) {
        throw FormatException(
          'Supply a finite nonnegative dp for $check and a positive maximum width.',
        );
      }
    } else if (rule.containsKey('dp')) {
      throw FormatException('$check does not take dp.');
    }
  }
}

/// Validate the entire review before a tool can resize the running application.
void validateVisualReview(_Json spec) {
  _require(
    spec.keys.every(
      const {
        'preview',
        'viewports',
        'designSpec',
        'pairs',
        'learn',
        'states',
        'failOn',
      }.contains,
    ),
    'Visual review accepts preview, viewports, designSpec, pairs, learn, states and failOn.',
  );
  if (spec.containsKey('failOn')) {
    final kinds = spec['failOn'];
    _require(
      kinds is List &&
          kinds.isNotEmpty &&
          kinds.length <= _advisory.length &&
          kinds.toSet().length == kinds.length &&
          kinds.every(_advisory.contains),
      'Use distinct advisory names for visual.failOn. Choose from ${_advisory.join(", ")}.',
    );
  }
  if (spec.containsKey('learn')) {
    _require(
      const {'off', 'suggest', 'enforce'}.contains(spec['learn']),
      'Use off, suggest or enforce for visual.learn.',
    );
  }
  if (spec.containsKey('preview')) {
    _require(spec['preview'] is bool, 'preview must be a boolean.');
  }
  if (spec.containsKey('viewports')) {
    final views = spec['viewports'];
    if (views is! List || views.isEmpty || views.length > 4) {
      throw const FormatException('Specify 1–4 viewports.');
    }
    final seen = <String>{};
    for (final view in views) {
      final size = _presets[view] ?? view;
      final m = size is String ? _dimensions.firstMatch(size) : null;
      _require(
        m != null &&
            int.parse(m[1]!) <= 4096 &&
            int.parse(m[2]!) <= 4096 &&
            seen.add(size),
        'Use distinct phone, tablet, desktop or WxH viewports up to 4096 dp.',
      );
    }
  }
  if (spec.containsKey('states')) _validateStates(spec);
  if (spec.containsKey('designSpec')) {
    final rules = spec['designSpec'];
    if (rules is! Map || rules.isEmpty) {
      throw const FormatException('designSpec must contain approved values.');
    }
    for (final MapEntry(:key, :value) in rules.entries) {
      if (key == 'composition') {
        _validateComposition(value);
        for (final rule in value as List) {
          if (rule['at'] != null &&
              (spec['viewports'] as List?)?.contains(rule['at']) != true) {
            throw const FormatException(
              'Composition at must match a requested viewport.',
            );
          }
        }
        continue;
      }
      _require(
        const {'spacing', 'fontSizes', 'radii', 'colors'}.contains(key),
        'Use spacing, fontSizes, radii, colors or composition in designSpec.',
      );
      _require(
        value is List &&
            value.isNotEmpty &&
            value.length <= 128 &&
            value.every(
              (v) => key == 'colors'
                  ? v is String && _color.hasMatch(v)
                  : v is num && v.isFinite && v >= 0,
            ),
        'designSpec.$key needs 1–128 ${key == 'colors' ? '#RRGGBB or #AARRGGBB colors' : 'nonnegative numbers'}.',
      );
    }
  }
  if (!spec.containsKey('pairs')) return;
  final pairs = spec['pairs'];
  if (pairs is! List || pairs.isEmpty || pairs.length > 4) {
    throw const FormatException('Specify 1–4 visual pairs.');
  }
  for (final pair in pairs) {
    if (pair is! Map ||
        !pair.keys.every(const {'reference', 'target', 'checks'}.contains)) {
      throw const FormatException(
        'A pair accepts reference, target and checks.',
      );
    }
    for (final name in ['reference', 'target']) {
      final key = pair[name];
      _require(
        key is String &&
            key.isNotEmpty &&
            key.trim() == key &&
            key.length <= 160 &&
            !RegExp(r'[\x00-\x1f]').hasMatch(key),
        'Pair $name must be an exact widget key of 1–160 characters.',
      );
    }
    _require(pair['reference'] != pair['target'], 'Choose two distinct keys.');
    if (pair.containsKey('checks')) {
      final checks = pair['checks'];
      _require(
        checks is List &&
            checks.isNotEmpty &&
            checks.length <= _checks.length &&
            checks.every(_checks.containsKey) &&
            checks.toSet().length == checks.length,
        'Choose distinct checks from ${_checks.keys.join(", ")}.',
      );
    }
  }
}

// Only explicit project rules and concrete accessibility/layout failures block
// the review. Material grid suggestions and intentional ellipses need judgment.
const _auditHints = {
  'overflows': (
    'Layout overflows',
    'Inspect the first tight ancestor. Let text wrap and recheck constraints.',
  ),
  'clippedElements': (
    'Clipped interactive elements',
    'Check the clip bounds and scroll clearance for the control.',
  ),
  'crampedScrollables': (
    'Cramped scrollables',
    'Give the scrollable space after fixed children and safe insets.',
  ),
  'tapTargets': (
    'Small tap targets',
    'Enlarge the interactive area with internal padding or minimumSize.',
  ),
  'lowContrast': (
    'Low contrast text',
    'Pair the foreground and background theme colors and measure contrast again.',
  ),
  'unlabeled': (
    'Controls without a label',
    'Add a localized tooltip or semantic label describing the action.',
  ),
  'compositionErrors': (
    'Composition violations',
    'Compare the measured layout with the requested composition rules.',
  ),
  'textHeight': (
    'Text cut by height',
    'Give the text more vertical space. Let tiles grow with text scale.',
  ),
  'smallNavigation': (
    'Undersized selection labels',
    'Check text scaling and available space for the selected and unselected labels.',
  ),
  'narrowText': (
    'Narrow text columns',
    'Check column count and fixed sidebars. Consider stacking panes as available width shrinks.',
  ),
  'fieldAlignment': (
    'Misaligned form fields',
    'Compare directional padding and width constraints with adjacent inputs.',
  ),
  'panelGutters': (
    'Wide or uneven side margins',
    'Check for cumulative horizontal insets. Try one shared directional inset and compare at large text. Keep intentional space for other controls.',
  ),
  'panelAlignment': (
    'Inconsistent row bounds',
    'Compare this row’s outer padding and width constraints with its neighbors. Preserve intentional indentation.',
  ),
  'nestedPanels': (
    'Repeated nested surfaces',
    'Try a single decorated layer per row. Keep separate surfaces for independent actions and recheck touch targets.',
  ),
  'sectionSpacing': (
    'Unclear section boundaries',
    'Keep each heading closer to its own paragraph than the previous one. Use sectionStack to check uniform sections.',
  ),
  'summaryDrift': (
    'Inconsistent summary rows',
    'Check the measured row against its peers. Preserve intended status colors and totals. Use summaryRows for uniform groups.',
  ),
  'peerDrift': (
    'Style differs from peers',
    'Check for an intentional variant before matching the repeated component.',
  ),
  'cardStack': (
    'Repeated single-action cards',
    'Try the same actions on a shared surface with ListTile.divideTiles. Keep cards that communicate grouping, selection or separate actions.',
  ),
  'gridSpace': (
    'Spare grid height',
    'Try a smaller mainAxisExtent at this size. Preserve the tap area and recheck the longest caption at large text. Keep generous spacing when it helps scanning.',
  ),
  'gridAlignment': (
    'Misaligned grid icons',
    'Compare directional padding and Align on the icon wrapper. Check for deliberate optical correction.',
  ),
  'rowAlignment': (
    'Misaligned list titles',
    'Compare directional contentPadding and the surrounding ListTileTheme. Keep intentional indentation for child items.',
  ),
  'weakHierarchy': (
    'Weak heading emphasis',
    'Compare the title with local TextTheme roles. Check whether color or whitespace already distinguishes it.',
  ),
  'unevenGaps': (
    'Uneven gaps between peers',
    'Check for an intentional group boundary before matching the neighboring gap.',
  ),
  'designMismatches': (
    'Outside designSpec',
    'Choose the nearest approved token for this role in designSpec.',
  ),
  'readingOrderJumps': (
    'Reading order jumps',
    'Check screen reader order against the visual grouping.',
  ),
  'clippedText': (
    'Truncated text',
    'Check that truncation is intentional at large text sizes.',
  ),
  'coveredText': (
    'Text behind a floating button',
    'Confirm the last row can scroll above the floating action.',
  ),
  'offGridSpacing': (
    'Spacing off the 4dp grid',
    'Compare deliberate spacing with neighboring components.',
  ),
  'offGridRadii': (
    'Corner radii off the 4dp grid',
    'Check whether the shape comes from a shared component.',
  ),
  'outsideScheme': (
    'Outside the ColorScheme',
    'Check whether the color is a deliberate brand exception.',
  ),
};

/// Explicit alternatives for a new component with no local peers. Send
/// only the contracts selected by the author, once per distinct pattern.
const designPatterns = {
  'sectionStack':
      'Use 2–6 plain Text heading/body pairs in order. Align starts and match size, weight and color per role. Headings need larger type or heavier weight at equal size. Keep 4–16dp inside each pair and at least 8dp more between sections. Match starts and each gap group within 2dp. Allow wrapping at 2×.',
  'summaryRows':
      'Use 3–6 plain Text label/value pairs in row order. Align label starts and value ends, use a consistent type and text color per column and equal vertical gaps. Allow labels to wrap, keep at least 8dp between columns and check at 2×. Exclude emphasized totals and status colors.',
  'fieldPair':
      'Two equal TextField or TextFormField keys in reading order. Use LayoutBuilder to stack or share a row. Keep each field fully visible at 144–560dp width with 8–32dp between. Align starts when stacked or tops in a row. Width and alignment tolerance 2dp.',
  'emptyState':
      'Two plain Text keys, title then explanation. Use larger type or the same size with heavier weight for the title. Leave 4–24dp between boxes. Wrap within 560dp and keep all lines visible. Align line starts or centers within 2dp. Explain the next step.',
  'primaryAction':
      'One enabled Material button key. Keep a visible touch target of at least 48×48dp and its center reachable. In compact themes try VisualDensity.standard and minimumSize: Size(48, 48) on this button. After typing, verify the keyboard is open and recheck. Collapse optional decoration before sacrificing the action.',
};

Map<String, String> selectedPatterns(Map visual) {
  final rules = visual['designSpec']?['composition'] as List? ?? const [];
  return {
    for (final rule in rules)
      if (designPatterns[rule['check']] case final String guidance)
        rule['check'] as String: guidance,
  };
}

const _compositionAdvice = {
  ...designPatterns,
  'start':
      'Match the directional padding of the reference. Check the nearest constrained parent.',
  'top':
      'Align the top edges. Check Row crossAxisAlignment and vertical padding.',
  'gapX':
      'Measure the horizontal space in reading order. Check padding on both children and Row.spacing.',
  'gapY':
      'Check both vertical insets and Column.spacing. Avoid stacking duplicate padding.',
  'maxWidth':
      'Use the project content width constraint and allow the child to shrink on phones.',
  'hierarchy':
      'Reuse the app’s heading TextTheme role. Check inherited styles and text scaling.',
};
const _advisory = {
  'textHeight',
  'smallNavigation',
  'narrowText',
  'fieldAlignment',
  'summaryDrift',
  'panelGutters',
  'panelAlignment',
  'nestedPanels',
  'sectionSpacing',
  'peerDrift',
  'cardStack',
  'rowAlignment',
  'gridSpace',
  'gridAlignment',
  'weakHierarchy',
  'unevenGaps',
  'readingOrderJumps',
  'clippedText',
  'coveredText',
  'offGridSpacing',
  'offGridRadii',
  'outsideScheme',
};

bool _validCounts(Map counts, {bool design = false}) =>
    counts.keys.toSet().containsAll([
      'overflows',
      'tapTargets',
      'unlabeled',
      'lowContrast',
      'readingOrderJumps',
      if (design) 'designMismatches',
    ]) &&
    counts.entries.every(
      (entry) =>
          _auditHints.containsKey(entry.key) &&
          entry.value is int &&
          entry.value >= 0,
    );

/// A clean screen after fixture cleanup must never erase an issue seen in
/// a transient state (e.g. a dialog with the keyboard open).
void includePhaseReviews(_Json review, List phases, {List failOn = const []}) {
  final findings = review['findings'] as List;
  for (final phase in phases) {
    final audit = phase['review'];
    if (audit == null) continue;
    final counts = audit['findings'];
    if (counts is! Map ||
        !_validCounts(counts) ||
        audit['incomplete'] != false) {
      review['passed'] = false;
      review['incomplete'] = true;
      findings.add({
        'phase': phase['name'],
        'severity': 'incomplete',
        'kind': 'coverage',
        'advice': 'This case did not return complete visual evidence.',
      });
      continue;
    }
    for (final MapEntry(:key, :value) in counts.entries) {
      if (value == 0) continue;
      final advisory = _advisory.contains(key) && !failOn.contains(key);
      if (!advisory) review['passed'] = false;
      findings.add({
        'phase': phase['name'],
        'kind': key,
        'count': value,
        'severity': advisory ? 'advisory' : 'error',
        'advice': _auditHints[key]!.$2,
      });
    }
  }
}

String _short(String value, [int max = 180]) =>
    value.length <= max ? value : '${value.substring(0, max)}…';

// The structured verdict determines pass/fail. Extract at most one example
// per category, keeping the first affected viewport and dropping quoted copy.
Map<String, String> _examples(String report) {
  final examples = <String, String>{};
  var viewport = '';
  String? pending;
  for (final raw in const LineSplitter().convert(_short(report, 32000))) {
    final line = raw.trim();
    if (line.startsWith('• ')) {
      viewport = '${_short(line.split(':').first, 50)} ';
      pending = null;
    } else if (pending != null) {
      final value = line
          .replaceFirst(RegExp(r'^- '), '')
          .replaceAll(RegExp(r'"[^"]*"'), '…');
      if (value.isNotEmpty) examples[pending] = _short('$viewport$value');
      pending = null;
    } else if (line.endsWith('):')) {
      for (final entry in _auditHints.entries) {
        if (!examples.containsKey(entry.key) &&
            line.startsWith(entry.value.$1)) {
          pending = entry.key;
          break;
        }
      }
    }
  }
  return examples;
}

// The app supplies its own approved values. Never turn a generic Material
// suggestion into the expected design or choose a color by numeric distance.
_Json _details(String key, String? example, Map? rules) {
  if (example == null) return {};
  if (key == 'tapTargets' || key == 'lowContrast') {
    final m =
        (key == 'tapTargets'
                ? RegExp(
                    r'Tap target ([\d.]+x[\d.]+) is smaller than (\d+x\d+)',
                  )
                : RegExp(r'contrast ([\d.]+:1) .*needs ([\d.]+:1)'))
            .firstMatch(example);
    if (m != null) return {'actual': m[1], 'minimum': m[2]};
  }
  if (key != 'designMismatches' || rules == null) return {};
  final m = RegExp(
    r' (padding|spacing|runSpacing|margin|gap|radius|type|text color|fill) '
    r'(#[0-9A-F]{8}|[\d.]+)(?:sp(?:/\d+)?)?(?: \(×\d+\))?$',
  ).firstMatch(example);
  if (m == null) return {};
  final group = switch (m[1]) {
    'type' => 'fontSizes',
    'radius' => 'radii',
    'fill' || 'text color' => 'colors',
    _ => 'spacing',
  };
  final values = rules[group];
  if (values is! List) return {};
  final options = values.toList();
  final observed = num.tryParse(m[2]!);
  if (observed != null && observed.isFinite && group != 'colors') {
    options.sort(
      (a, b) => (a - observed).abs().compareTo((b - observed).abs()),
    );
  }
  return {
    'property': m[1],
    'actual': observed ?? m[2],
    'approved': options.take(4).toList(),
    if (options.length > 4) 'approvedCount': options.length,
  };
}

String? _location(String? text) => text == null
    ? null
    : RegExp(r'lib[/\\][\w./\\-]+\.dart:\d+(?::\d+)?').firstMatch(text)?[0];

/// One audit per condition, one batch visibility check and up to eight inspections. All
/// measurements belong to this invocation, including after a hot reload.
Future<_Json> visualReview(
  _Json spec,
  _Call call, {
  bool learn = false,
  String? anchor,
}) async {
  validateVisualReview(spec);
  if (spec.containsKey('states') || anchor != null) {
    return _reviewStates(spec, call, learn, anchor: anchor);
  }
  final review = _Review(call);
  await review.audit(spec, learn);
  if (spec['pairs'] case final List pairs) {
    if (review.restored) await review.compare(pairs.cast<Map>());
  }
  return review.result();
}

class _Review {
  final _Call call;
  final findings = <_Json>[];
  final artifacts = <Object>[];
  final comparisons = <_Json>[];
  final summary = <String, dynamic>{};
  bool restored = false;
  List? samples;
  _Json? issues;
  Map? styleSites;
  _Review(this.call);

  _Json result() => {
    'passed': findings.every((item) => item['severity'] == 'advisory'),
    'incomplete': findings.any((item) => item['severity'] == 'incomplete'),
    'audit': summary,
    'samples': ?samples,
    'comparisons': comparisons,
    'findings': findings,
    'artifacts': artifacts,
  };

  void missing(String kind, String advice, [_Json details = const {}]) =>
      findings.add({
        'severity': 'incomplete',
        'kind': kind,
        'advice': advice,
        ...details,
      });

  Future<_Json> request(String tool, _Json args) async {
    final reply = await call(tool, args);
    final files = reply['artifacts'];
    if (files is List) {
      for (final file in files.take(5)) {
        final id = file is Map ? file['id'] : file;
        if (id is! String ||
            id.isEmpty ||
            id.length > 128 ||
            artifacts.length >= 14 ||
            (file is Map &&
                file.containsKey('bytes') &&
                (file['bytes'] is! int || file['bytes'] <= 0))) {
          continue;
        }
        artifacts.add(
          file is Map
              ? {
                  'id': id,
                  if (file['bytes'] is int) 'bytes': file['bytes'],
                  if (file['path'] is String) 'path': _short(file['path'], 512),
                }
              : id,
        );
      }
    }
    if (reply['truncated'] == true || reply['incomplete'] == true) {
      missing(
        tool,
        'Retrieve the complete session result before using these measurements.',
      );
    }
    return reply;
  }

  Future<void> audit(
    _Json spec,
    bool learn, {
    String? condition,
    String? anchor,
  }) async {
    final expected = (spec['viewports'] as List?)?.length ?? 1;
    final reply = await request('audit_screen_health', {
      'designQuality': true,
      'condition': ?condition,
      'anchor': ?anchor,
      if (learn) 'conventions': true,
      for (final name in ['designSpec', 'preview', 'viewports'])
        if (spec.containsKey(name)) name: spec[name],
    });
    final facts = reply['result'];
    if (facts is! Map) {
      missing(
        'audit',
        'No structured audit. Check the connected app and server versions.',
      );
      return;
    }
    if (condition != null) {
      final measurements = _verifiedStates(
        facts['conditions'],
        condition,
        spec['viewports'] as List?,
        anchored: anchor != null,
      );
      if (measurements == null) {
        missing(
          'condition',
          'No verified $condition sample for every size. Check the SDK and keyboard state.',
        );
      } else {
        summary['conditions'] = measurements;
        if (anchor != null) {
          for (final sample in measurements) {
            if (sample['anchorVisible'] != true) {
              missing(
                'anchor',
                sample['anchorVisible'] == false
                    ? 'The screen marker is hidden, missing or ambiguous. Check the responsive layout.'
                    : 'The screen marker was not verified. Check the server and SDK versions.',
                {'viewport': sample['viewport']},
              );
            }
          }
        }
      }
    }
    if (learn && facts['conventions'] is List) samples = facts['conventions'];
    restored = reply['ok'] == true && facts['restored'] == true;
    final counts = facts['findings'];
    summary.addAll({
      'expected': expected,
      'audited': facts['audited'] is int ? facts['audited'] : 0,
      'restored': facts['restored'] == true,
      if (facts['status'] is String) 'status': _short(facts['status'], 24),
      if (facts['loading'] == true) 'loading': true,
      for (final key in ['failed', 'skipped'])
        if (facts[key] is int && facts[key] != 0) key: facts[key],
      if (spec.containsKey('viewports')) 'viewports': spec['viewports'],
    });
    if (!restored ||
        facts['truncated'] == true ||
        facts['status'] != 'ok' ||
        facts['incomplete'] != false ||
        facts['loading'] != false ||
        facts['failed'] != 0 ||
        facts['skipped'] != 0 ||
        facts['audited'] != expected) {
      missing(
        'audit',
        'Check layout coverage and the original viewport. Repeat on a settled screen with real constraints.',
        {if (facts['reason'] is String) 'reason': _short(facts['reason'])},
      );
    }
    if (spec['preview'] == true) {
      final shots = artifacts
          .map((a) => a is Map ? a['id'] : a)
          .whereType<String>()
          .where((id) => id.endsWith('.png'))
          .toSet()
          .length;
      summary['previews'] = shots;
      if (shots != expected) {
        missing('preview', 'Capture one preview per requested viewport.', {
          'expected': expected,
          'actual': shots,
        });
      }
    }
    if (counts is! Map || !_validCounts(counts, design: true)) {
      missing(
        'coverage',
        'Design or accessibility counts are missing or invalid. Check the SDK and rerun the audit.',
      );
      return;
    }
    // Keep uncapped counts for comparisons even when the human-facing
    // list of advisory examples is shortened.
    if (anchor != null) {
      final proofs = facts['conditions'];
      if (proofs is List &&
          proofs.length == 1 &&
          proofs.first is Map &&
          proofs.first['styleSites'] is Map) {
        styleSites = proofs.first['styleSites'] as Map;
      }
      issues = {
        for (final item in counts.entries)
          if (item.value != 0) item.key: item.value,
      };
    }
    final rules = spec['designSpec']?['composition'];
    if (rules is List) {
      checkComposition(
        rules,
        spec['viewports'] as List?,
        facts['composition'],
        counts['compositionErrors'],
      );
    }
    final examples = _examples(reply['text'] is String ? reply['text'] : '');
    if (facts['layoutHints'] case final List hints) {
      for (final row in hints.take(8)) {
        if (row is! Map) continue;
        final kind = row['kind'],
            view = row['viewport'],
            source = row['source'],
            details = row['details'];
        if (kind is! String ||
            !_advisory.contains(kind) ||
            view is! String ||
            !_dimensions.hasMatch(view) ||
            source is! String ||
            _location(source) != source ||
            details is! String) {
          continue;
        }
        examples[kind] = _short(
          '• $view $source ${details.replaceAll(RegExp(r'"[^"]*"'), '…')}',
        );
      }
    }
    for (final MapEntry(:key, :value) in counts.entries) {
      if (value == 0 || (key == 'compositionErrors' && rules != null)) continue;
      final example = examples[key];
      findings.add({
        'severity':
            _advisory.contains(key) &&
                !(spec['failOn'] as List? ?? const []).contains(key)
            ? 'advisory'
            : 'error',
        'kind': key,
        'count': value,
        'example': ?example,
        'location': ?_location(example),
        ..._details(key, example, spec['designSpec']),
        'advice': _auditHints[key]!.$2,
      });
    }
  }

  // A server that ignored a new rule, skipped a viewport, or sent duplicate
  // samples cannot certify a clean layout, even if other counts are zero.
  void checkComposition(List rules, List? views, dynamic rows, dynamic errors) {
    final expected = rules.fold<int>(
      0,
      (n, rule) => n + (rule['at'] != null ? 1 : views?.length ?? 1),
    );
    final sizes = views == null
        ? null
        : {for (final v in views) _presets[v] ?? v};
    final seen = <(String, int)>{};
    var failed = 0;
    if (rows is List && rows.length == expected) {
      for (final row in rows) {
        if (row is! Map) continue;
        final index = row['rule'];
        final view = row['viewport'];
        if (index is! int ||
            index < 1 ||
            index > rules.length ||
            view is! String ||
            !_dimensions.hasMatch(view) ||
            (sizes != null && !sizes.contains(view)))
          continue;
        final rule = rules[index - 1];
        final check = rule['check'];
        final at = rule['at'];
        if ((at != null && (_presets[at] ?? at) != view) ||
            row['check'] != check ||
            row['passed'] is! bool ||
            row['reason'] != null ||
            !['actual', 'expected'].every(
              (key) =>
                  row[key] is String &&
                  (row[key] as String).trim().isNotEmpty &&
                  (row[key] as String).length <= 160,
            ) ||
            !seen.add((view, index)))
          continue;
        if (row['passed'] == true) continue;
        failed++;
        final keys = rule['keys'] as List;
        final heading = check == 'hierarchy';
        final indexed = check == 'summaryRows' || check == 'sectionStack';
        final target = row['targetIndex'], reference = row['referenceIndex'];
        if (indexed &&
            (target is! int ||
                reference is! int ||
                target == reference ||
                target < 0 ||
                target >= keys.length ||
                reference < 0 ||
                reference >= keys.length)) {
          missing(
            'composition',
            'Missing or invalid pair indices. Update the SDK and server.',
          );
          continue;
        }
        findings.add({
          'severity': 'error',
          'kind': check,
          'viewport': view,
          'rule': index,
          'target': indexed
              ? keys[target]
              : heading
              ? keys.first
              : keys.last,
          if (indexed)
            'reference': keys[reference]
          else if (keys.length == 2)
            'reference': heading ? keys.last : keys.first,
          for (final pair in [
            ('location', heading ? 'reference' : 'source'),
            ('referenceLocation', heading ? 'source' : 'reference'),
          ])
            if (row[pair.$2] is String) pair.$1: _short(row[pair.$2]),
          'actual': row['actual'],
          'expected': row['expected'],
          'advice': _compositionAdvice[check],
        });
      }
    }
    summary['compositionChecked'] = seen.length;
    if (seen.length != expected || errors != failed) {
      missing(
        'composition',
        'Check exact visible keys and SDK versions. Each rule needs one result per applicable viewport.',
        {'measured': seen.length, 'expected': expected},
      );
    }
  }

  Future<void> compare(List<Map> pairs) async {
    final keys = <String>{
      for (final pair in pairs) ...[pair['reference'], pair['target']],
    };
    // Inspection can scroll to a missing key. Check the current screen first.
    final visible = await request('assert_widget', {
      'asserts': [
        for (final key in keys) {'key': key, 'visibility': 'visible'},
      ],
    });
    final result = visible['result'];
    if (visible['ok'] != true ||
        result is! Map ||
        result['incomplete'] == true ||
        result['truncated'] == true ||
        result['passed'] != true ||
        result['total'] != keys.length ||
        result['passedCount'] != keys.length) {
      missing(
        'visibility',
        'Show both controls on the same screen and confirm exact widget keys before comparing.',
        {'keys': keys.toList()},
      );
      return;
    }

    final widgets = <String, Map>{};
    for (final key in keys) {
      final reply = await request('inspect_widget', {
        'key': key,
        'style': true,
        'layout': true,
      });
      final data = _inspection(reply);
      final widget = data?['widget'];
      if (data == null || widget is! Map || widget['key'] != key) {
        missing(
          'inspection',
          'No exact inspection. Use a unique explicit key on the rendered component.',
          {'target': key},
        );
        continue;
      }
      widgets[key] = data;
      final issues = data['issues'];
      if (issues is List && issues.isNotEmpty) {
        findings.add({
          'severity': 'error',
          'kind': 'layout',
          'target': key,
          'location': ?_source(data),
          if (issues.first is String) 'example': _short(issues.first),
          'advice':
              'Check the first constraining ancestor in inspect_widget(layout: true).',
        });
      }
    }
    for (final pair in pairs) {
      final reference = widgets[pair['reference']];
      final target = widgets[pair['target']];
      if (reference == null || target == null) continue;
      final details = {
        'target': pair['target'],
        'reference': pair['reference'],
        'location': ?_source(target),
        'referenceLocation': ?_source(reference),
      };
      final matched = <String>[];
      final checks = (pair['checks'] as List? ?? _defaultChecks).cast<String>();
      for (final check in checks) {
        final expected = _measure(reference, check);
        final actual = _measure(target, check);
        if (expected == null || actual == null) {
          missing(
            check,
            'Select a narrower widget with fully measured $check. Mixed, missing or capped styles cannot be compared.',
            {
              ...details,
              'unmeasured': [
                if (expected == null) pair['reference'],
                if (actual == null) pair['target'],
              ],
            },
          );
          continue;
        }
        final differences = {
          ...expected.keys,
          ...actual.keys,
        }.where((k) => !_equal(expected[k], actual[k])).toList();
        if (differences.isEmpty) {
          matched.add(check);
        } else {
          // Show the first actionable difference and count the rest. A form
          // can contain dozens of runs. Do not include any user-entered text.
          final property = differences.first;
          findings.add({
            'severity': 'error',
            'kind': check,
            ...details,
            'property': property,
            'expected': expected[property],
            'actual': actual[property],
            'differences': differences.length,
            'advice': _checks[check],
          });
        }
      }
      comparisons.add({...details, 'matched': matched, 'checks': checks});
    }
  }
}

String? _source(Map data) {
  final source = data['source'];
  return source is Map && source['loc'] is String
      ? _short(source['loc'])
      : null;
}

// inspect_widget returns JSON as text. Some clients also expose these fields
// directly. Never parse a truncated text prefix as a successful inspection.
Map? _inspection(_Json reply) {
  if (reply['ok'] != true) return null;
  dynamic data = reply['result'];
  if (data is! Map || !data.containsKey('widget')) {
    final raw = reply['text'];
    if (raw is! String || raw.length > 65536) return null;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }
  if (data is! Map ||
      data['error'] != null ||
      data['incomplete'] == true ||
      data['truncated'] == true ||
      (data['issues'] != null && data['issues'] is! List)) {
    return null;
  }
  return data;
}

bool _equal(Object? a, Object? b) {
  if (a is List && b is List) {
    return a.length == b.length && a.indexed.every((e) => e.$2 == b[e.$1]);
  }
  return a == b;
}

bool _number(Object? value) => value is num && value.isFinite;

bool _insets(Object? value) =>
    value is List && value.length == 4 && value.every(_number);

/// Compare measured properties in paint-tree order. A related component with
/// different copy can match. Missing data is never an empty successful match.
_Json? _measure(Map data, String check) {
  if (check == 'size') {
    // LayoutExplorer preserves fractional dp. SourceLocator bounds round.
    final layout = data['layout'];
    if (layout is List && layout.isNotEmpty && layout.first is String) {
      final size = RegExp(
        r'  (\d+(?:\.\d+)?)×(\d+(?:\.\d+)?)  ',
      ).firstMatch(_short(layout.first, 512));
      if (size != null) {
        final w = num.tryParse(size[1]!);
        final h = num.tryParse(size[2]!);
        if (w == null ||
            h == null ||
            !w.isFinite ||
            !h.isFinite ||
            w <= 0 ||
            h <= 0) {
          return null;
        }
        return {'width': w, 'height': h};
      }
    }
    final bounds = data['widget']['bounds'];
    if (bounds is! Map ||
        !_number(bounds['w']) ||
        !_number(bounds['h']) ||
        bounds['w'] <= 0 ||
        bounds['h'] <= 0) {
      return null;
    }
    return {'width': bounds['w'], 'height': bounds['h']};
  }
  final style = data['style'];
  if (style is! Map ||
      style['truncated'] == true ||
      style['incomplete'] == true) {
    return null;
  }
  if ((check == 'fill' || check == 'radius') &&
      style['note'] is String &&
      style['note'].contains('CustomPaint')) {
    return null;
  }
  final out = <String, dynamic>{};
  final String field = switch (check) {
    'typography' => 'text',
    'padding' => 'padding',
    _ => 'boxes',
  };
  final rows = style[field];
  if (rows != null && (rows is! List || rows.length > 8)) return null;
  for (final (i, row) in (rows as List? ?? const []).indexed) {
    if (row is! Map) return null; // Includes "+N more" from StyleExplorer.
    switch (check) {
      case 'typography':
        if (row['mixed'] == true ||
            !_number(row['size']) ||
            !_number(row['weight'])) {
          return null;
        }
        for (final name in [
          'size',
          'weight',
          'font',
          'height',
          'letterSpacing',
          'scaled',
          'italic',
          'decoration',
          'color',
        ]) {
          if (!row.containsKey(name)) continue;
          final value = row[name];
          final valid = switch (name) {
            'font' || 'decoration' => value is String && value.length <= 96,
            'color' => value is String && _color.hasMatch(value),
            'italic' => value is bool,
            _ => _number(value),
          };
          if (!valid) return null;
          out['text[$i].$name'] = value;
        }
      case 'padding':
        if (!_insets(row['ltrb'])) return null;
        out['padding[$i].ltrb'] = row['ltrb'];
      case 'fill':
        if (row.containsKey('gradient')) return null; // No direction/stops.
        if (row.containsKey('color')) {
          if (row['color'] is! String || !_color.hasMatch(row['color'])) {
            return null;
          }
          out['boxes[$i].color'] = row['color'];
        }
      case 'radius':
        if (row.containsKey('radius')) {
          if (!_number(row['radius']) && !_insets(row['radius'])) return null;
          out['boxes[$i].radius'] = row['radius'];
        }
        if (row.containsKey('shape')) {
          if (row['shape'] is! String || row['shape'].length > 80) return null;
          out['boxes[$i].shape'] = row['shape'];
        }
    }
  }
  if (out.isNotEmpty) return out;
  final around = style['paddingAround'];
  if (check == 'padding' && around is Map && _insets(around['ltrb'])) {
    return {'paddingAround.ltrb': around['ltrb']};
  }
  final behind = style['behind'];
  if (check == 'fill' &&
      behind is Map &&
      behind['color'] is String &&
      !behind.containsKey('gradient') &&
      _color.hasMatch(behind['color'])) {
    return {'behind.color': behind['color']};
  }
  return null;
}
