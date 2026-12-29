/// What the last action response said was tappable, so the next one can
/// say "same" or only the difference. tap_widget averaged 839 characters in
/// field sessions, a third of it the same ten labels again.
///
/// The list of shown labels comes back at least every fourth time and after two
/// minutes: an agent whose context was compacted must not be left with
/// "same as before" and no "before".
class ScreenMemory {
  static const _maxShort = 3;
  static const _fresh = Duration(minutes: 2);

  List<String>? _last;
  int _lastCount = 0;
  int _short = 0;
  DateTime _fullAt = DateTime(0);

  void reset() => _last = null;

  /// Keep whole selectors. A few feed rows can otherwise repeat a page
  /// of article text on every action, crowding out the actual result.
  String tappable(List<String> labels, int count, {DateTime? at}) {
    // Keep short controls even at the bottom (e.g. navigation tabs).
    const budget = 320;
    final crowded =
        labels.fold<int>(0, (n, label) => n + label.length + 4) > budget;
    final shown = <String>[];
    var left = budget;
    for (final label in labels) {
      final cost = label.length + 4;
      if (cost > left || (crowded && label.length > 96)) continue;
      shown.add(label);
      left -= cost;
    }
    if (shown.isEmpty) {
      reset();
      return 'Tappable now ($count): see get_interactive_elements.';
    }
    final now = at ?? DateTime.now();
    final last = _last;
    final quoted = shown.map((e) => '"$e"').join(', ');
    String full() {
      // A delta is not a new list. Keep later deltas relative to the
      // last list the caller actually saw.
      _last = shown;
      _lastCount = count;
      _short = 0;
      _fullAt = now;
      final rest = count - shown.length;
      return 'Tappable now ($count): $quoted'
          '${rest > 0 ? ' (+$rest more: get_interactive_elements)' : ''}';
    }

    final String line;
    if (last == null ||
        _short >= _maxShort ||
        now.difference(_fullAt) > _fresh) {
      line = full();
    } else {
      final added = shown.where((e) => !last.contains(e)).toList();
      final removed = last.where((e) => !shown.contains(e)).toList();
      // A repeated label can move or change multiplicity while the set
      // of labels stays the same. And unseen rows may have changed.
      if (added.isEmpty &&
          removed.isEmpty &&
          count == _lastCount &&
          last.length == shown.length &&
          shown.indexed.every((e) => e.$2 == last[e.$1])) {
        _short++;
        line = count > shown.length
            ? 'Tappable now ($count): ${shown.length} shown labels unchanged.'
            : 'Tappable now ($count): same labels as last listed.';
      } else if (shown.length > 5 &&
          shown.length == count &&
          last.length == _lastCount &&
          shown.toSet().length == shown.length &&
          last.toSet().length == last.length &&
          (added.isNotEmpty || removed.isNotEmpty) &&
          added.length + removed.length <= 4) {
        _short++;
        line =
            'Tappable now ($count): labels as last listed'
            '${added.isEmpty ? '' : ', plus ${added.map((e) => '"$e"').join(', ')}'}'
            '${removed.isEmpty ? '' : ', without ${removed.map((e) => '"$e"').join(', ')}'}'
            '.';
      } else {
        line = full();
      }
    }
    return line;
  }
}
