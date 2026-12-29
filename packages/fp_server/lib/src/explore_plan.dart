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
