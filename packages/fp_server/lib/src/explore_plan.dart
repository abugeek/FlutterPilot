import 'dart:convert';

import 'redaction.dart';

/// Dynamic ids and queries are data. Use the visible structure for changes
/// within a route, e.g. a dialog, selected toggle or a new set of controls.
String crawlRoute(String route) => Redaction.text(
  route.split('#').first,
).split('?').first.replaceAll(RegExp(r'/(\d+|[0-9a-f-]{8,})(?=/|$)'), '/:id');

String explorationState(Map screen) => jsonEncode([
  crawlRoute(screen['route'] as String),
  screen['shape'],
  for (final c in screen['controls']) [c['type'], c['source'], c['state']],
]);

String plausibleText(String label) {
  final lower = label.toLowerCase();
  if (lower.contains('email')) return 'agent@example.invalid';
  if (lower.contains('phone')) return '2025550100';
  if (RegExp('number|quantity|amount|age').hasMatch(lower)) return '23';
  return 'sample';
}

Iterable<List<T>> shorterPaths<T>(List<T> path) sync* {
  Iterable<List<T>> choose(int start, int n) sync* {
    if (n == 0) {
      yield <T>[];
      return;
    }
    for (var i = start; i <= path.length - n; i++) {
      for (final tail in choose(i + 1, n - 1)) {
        yield [path[i], ...tail];
      }
    }
  }

  for (var n = 0; n < path.length; n++) {
    yield* choose(0, n);
  }
}

/// Cover submission and boundary inputs before trying permutations.
int fieldPriority(String value, String example, {required bool submit}) {
  if (submit) return value == example ? 0 : 3;
  return value.length >= 1024 || value == '🚀' ? 0 : 1;
}

/// A slow confirmation (notably a spinner) must not hold up other workers.
Future<void> drainSearch(
  int workers,
  Future<void> Function()? Function() take,
) async {
  final active = <Future<void>>{};
  while (true) {
    while (active.length < workers) {
      final job = take();
      if (job == null) break;
      late final Future<void> done;
      done = job().whenComplete(() => active.remove(done));
      active.add(done);
    }
    if (active.isEmpty) return;
    await Future.any(active);
  }
}

/// Only short labels. Even three runs in quick succession can agree on a
/// date, count, generated identifier, relative time or transient status.
bool stableLabel(String text) =>
    text.length >= 3 &&
    text.length <= 72 &&
    text.trim() == text &&
    RegExp(r"^[\p{L}][\p{L}\p{M} &'_-]*$", unicode: true).hasMatch(text) &&
    !RegExp(
      r'\b(today|tomorrow|yesterday|ago|now|just|loading|saving|please wait|'
      r'monday|tuesday|wednesday|thursday|friday|saturday|sunday|'
      r'id|uuid|bearer|password|otp|secret|token|email|phone|error|failed|retry)\b',
      caseSensitive: false,
    ).hasMatch(text) &&
    !Redaction.isSecret(text) &&
    Redaction.text(text) == text;

/// Prefer a heading and up to two pieces of supporting copy. Buttons alone don't
/// tell us that the correct destination opened.
List<String> journeyContent(Set<String> old, Map after) {
  if (after['loading'] == true) return [];
  final labels = (after['labels'] as List? ?? []).whereType<String>();
  return labels
      .where((s) => !old.contains(s) && stableLabel(s))
      .toSet()
      .take(3)
      .toList();
}

Iterable<List<T>> reductionCandidates<T>(List<T> path) sync* {
  if (path.length <= 3) {
    yield* shorterPaths(path);
    return;
  }
  for (var i = 0; i < path.length; i++) {
    yield List.of(path)..removeAt(i);
  }
}

/// Flutter appends the tab position to some semantics labels. Replay the
/// visible label alone so inserting another tab needn't break the flow.
String? journeyKey(Object? selector) {
  if (selector is! String) return null;
  final key = selector.replaceFirst(RegExp(r' Tab \d+ of \d+$'), '');
  return stableLabel(key) ? key : null;
}
