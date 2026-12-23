import 'dart:convert';
import 'control_cursor.dart';
import 'failure_guard.dart';

/// Replace the middle of long runs with a count and a recovery instruction.
List<dynamic> collapseRepeatedElements(List elements, {int threshold = 4}) {
  if (elements.length <= threshold) return elements;
  final result = <dynamic>[];
  var i = 0;
  while (i < elements.length) {
    final current = elements[i];
    final type = current is Map ? current['type'] : null;
    var end = i + 1;
    while (end < elements.length &&
        elements[end] is Map &&
        elements[end]['type'] == type) {
      end++;
    }
    final length = end - i;
    if (length > threshold && type != null) {
      result.add(elements[i]);
      result.add(elements[i + 1]);
      result.add({
        'type': type,
        'collapsed': true,
        'collapsedCount': length - 3,
        'note':
            '${length - 3} more $type elements omitted; pass collapse:false to show all',
      });
      result.add(elements[end - 1]);
    } else {
      result.addAll(elements.getRange(i, end));
    }
    i = end;
  }
  return result;
}

/// One successful read per device. Always inspect the live app first. Compare
/// the actual filtered rows, including rows that collapse will hide, so a
/// changed toggle in the middle of a list cannot be reported as unchanged.
class InteractiveElements {
  String? _previous;

  final cursor = ControlCursor();
  final failedTap = FailureGuard();
  void reset() {
    _previous = null;
    cursor.reset();
    failedTap.reset();
  }

  String render(
    List raw, {
    List<String> types = const [],
    String query = '',
    bool collapse = true,
    bool compact = false,
    bool diff = false,
  }) {
    final wanted = types.map((t) => t.toLowerCase()).toSet();
    final needle = query.toLowerCase();
    final matches = raw.whereType<Map>().where((row) {
      if (wanted.isNotEmpty &&
          !wanted.contains(row['type']?.toString().toLowerCase())) {
        return false;
      }
      return needle.isEmpty ||
          const ['key', 'identifier', 'text', 'label', 'type'].any(
            (field) =>
                row[field]?.toString().toLowerCase().contains(needle) ?? false,
          );
    }).toList();
    final snapshot = jsonEncode([
      needle,
      wanted.toList(),
      collapse,
      compact,
      raw.length,
      matches,
    ]);
    final unchanged = diff && _previous == snapshot;
    // Bound retention to one small screen. Oversized results are always full.
    _previous = snapshot.length <= 128 * 1024 ? snapshot : null;
    if (unchanged) {
      return jsonEncode({'unchanged': true, 'count': matches.length});
    }
    final rows = collapse ? collapseRepeatedElements(matches) : matches;
    return jsonEncode({
      'count': rows.length,
      'total': raw.length,
      if (matches.length != raw.length || rows.length < matches.length)
        'matched': matches.length,
      'elements': compact
          ? [
              for (final row in rows)
                Map.of(row as Map)
                  ..remove('source')
                  ..remove('bounds'),
            ]
          : rows,
      if (rows.length < matches.length) 'collapsed': true,
      'scope': 'on screen only',
      'note': 'Use scroll_into_view(key) for off-screen controls.',
    });
  }
}
