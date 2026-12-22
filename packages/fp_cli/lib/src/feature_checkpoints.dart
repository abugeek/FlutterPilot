part of 'feature_probe.dart';

// Only actions from the original fixture may advance the app. A checkpoint
// re-observes the result of a completed case while its setup is still active.
Map<String, String> _checkpointAnchors(FeaturePlan plan) {
  final setting = plan.visual['checkpoints'];
  if (!plan.visual.containsKey('checkpoints') || setting == false) {
    return const {};
  }
  if (setting != true && (setting is! Map || setting.isEmpty)) {
    throw const FormatException(
      'Use visual.checkpoints true or a map from case names to visible keys.',
    );
  }
  if (plan.data.containsKey('performance')) {
    throw const FormatException(
      'Run checkpoints separately from frame profiling.',
    );
  }
  final anchors = <String, String>{};
  final phases = plan.phases.toList();
  final names = <String>[];
  for (final phase in phases) {
    final name = phase['name'] as String? ?? '${names.last} (retry)';
    names.add(name);
    if (setting is Map && !setting.containsKey(name)) continue;
    final end = phase['steps'].last['arguments'] as Map;
    final anchor = setting is Map
        ? setting[name]
        : end['key'] ?? end['target'] ?? end['text'];
    if (anchor is! String ||
        anchor.trim().isEmpty ||
        anchor.length > 200 ||
        RegExp(r'[\x00-\x1f]').hasMatch(anchor)) {
      throw FormatException(
        'Checkpoint "$name" needs a visible key or exact label of 1–200 characters. For counts, supply a case-to-key map.',
      );
    }
    anchors[name] = anchor;
  }
  if (setting is Map && anchors.length != setting.length) {
    throw const FormatException(
      'Every visual.checkpoints entry must name a case or its "(retry)" phase.',
    );
  }
  final states = plan.visual['states'] as List? ?? const [];
  final samples =
      (states.length + (states.contains('keyboardOpen') ? 0 : 1)) *
      ((plan.visual['viewports'] as List?)?.length ?? 1);
  final screens = anchors.length + (anchors.containsKey(names.last) ? 0 : 1);
  if (samples * screens > 12) {
    throw const FormatException(
      'Limit checkpoints and the final review to 12 combined screens, states and viewports.',
    );
  }
  return anchors;
}

class _Checkpoints {
  _Checkpoints(this.plan, this.call, this.learn);
  final FeaturePlan plan;
  final FeatureCall call;
  final bool learn;
  final _screens = <FeatureJson>[];
  final _findings = <FeatureJson>[];
  final _images = <FeatureJson>[];
  final _ids = <String>{};
  FeatureJson? finalReview;
  bool incomplete = false;

  Future<bool> observe(String name) async {
    final anchor = plan.checkpoints[name];
    if (anchor == null) return true;
    final last = plan.lastPhaseName == name;
    // The final screen owns the reference pairs, composition rules and
    // convention sample. Earlier screens may contain entirely different UI.
    final spec = last
        ? plan.reviewSpec
        : <String, dynamic>{
            for (final field in ['viewports', 'states', 'preview', 'failOn'])
              if (plan.visual.containsKey(field)) field: plan.visual[field],
          };
    final review = await visualReview(
      spec,
      call,
      learn: last && learn,
      anchor: anchor,
    );
    if (last) finalReview = review;
    final unique = _appendImages(name, review, _ids, _images, _findings);
    final gap = review['incomplete'] != false || !unique;
    _findings.addAll([
      for (final row in review['findings'])
        {...row as Map<String, dynamic>, 'phase': name},
    ]);
    _screens.add({
      'phase': name,
      'passed': !gap && review['passed'] == true,
      'incomplete': gap,
      'states': review['states'],
    });
    incomplete = gap;
    return !gap;
  }

  // Both anchored reviews and the optional ordinary final review must
  // provide distinct evidence. The latter can also return bare file IDs.
  static bool _appendImages(
    String name,
    FeatureJson review,
    Set<String> ids,
    List<FeatureJson> images,
    List<FeatureJson> findings,
  ) {
    var unique = true;
    for (final file in review['artifacts'] as List) {
      final id = file is Map ? file['id'] : file;
      if (!ids.add(id)) {
        unique = false;
        findings.add({
          'phase': name,
          'kind': 'preview',
          'severity': 'incomplete',
          'advice':
              'A preview was reused across checkpoints. Check session evidence.',
        });
        continue;
      }
      images.add({if (file is Map) ...file else 'id': id, 'phase': name});
    }
    return unique;
  }

  FeatureJson merge([FeatureJson? finalScreen]) {
    final result = finalScreen ?? finalReview;
    final findings = <FeatureJson>[
      ..._findings,
      if (finalScreen != null)
        for (final row in finalScreen['findings'])
          {...row as Map<String, dynamic>, 'phase': plan.lastPhaseName},
    ];
    final images = [..._images];
    final unique =
        finalScreen == null ||
        _appendImages(
          plan.lastPhaseName,
          finalScreen,
          {..._ids},
          images,
          findings,
        );
    final gap = incomplete || result?['incomplete'] == true || !unique;
    return {
      ...?result,
      'checkpoints': _screens,
      'passed':
          !gap &&
          result?['passed'] == true &&
          _screens.every((s) => s['passed'] == true),
      'incomplete': gap,
      // Keep a failed checkpoint and its concrete layout issue ahead of
      // earlier style suggestions in the five-item CLI summary.
      'findings': [
        ...findings.where((f) => f['kind'] == 'anchor'),
        ...findings.where((f) => f['kind'] == 'overflows'),
        ...findings.where(
          (f) => f['severity'] == 'incomplete' && f['kind'] != 'anchor',
        ),
        ...findings.where(
          (f) => f['severity'] == 'error' && f['kind'] != 'overflows',
        ),
        ...findings.where((f) => f['severity'] == 'advisory'),
      ],
      'artifacts': images,
    };
  }
}
