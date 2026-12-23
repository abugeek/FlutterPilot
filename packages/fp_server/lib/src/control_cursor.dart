import 'dart:convert';
import 'dart:math';

/// One bounded revision per live device. A handle can only resolve to a
/// unique explicit key. Movement or a changed label invalidates it.
class ControlCursor {
  static final _random = Random.secure();
  String? _token;
  String? _route;
  bool _compact = false;
  List<String> _rows = const [];
  Map<int, String> _uniqueKeyByIndex = const {};
  static const _maxRows = 250;

  void reset() {
    _token = null;
    _route = null;
    _rows = const [];
    _uniqueKeyByIndex = const {};
  }

  Map<String, dynamic> read(
    List raw,
    String route,
    String since, {
    bool compact = false,
  }) {
    final maps = raw.whereType<Map>().toList();
    if (maps.length > _maxRows) {
      reset();
      return {
        'count': maps.length,
        'overflow': true,
        'note':
            'Too many controls for a revision. Use query or types without since.',
      };
    }
    final rows = <String>[];
    var totalChars = 0;
    for (final m in maps) {
      final encoded = jsonEncode(m);
      totalChars += encoded.length;
      if (totalChars > 128 * 1024) {
        reset();
        return {
          'count': maps.length,
          'overflow': true,
          'note':
              'Too many controls for a revision. Use query or types without since.',
        };
      }
      rows.add(encoded);
    }
    final prior = _rows;
    final valid = _token == since && _route == route && _compact == compact;
    _compact = compact;
    final changed = <int>[
      for (var i = 0; i < rows.length; i++)
        if (!valid || i >= prior.length || prior[i] != rows[i]) i,
    ];
    if (valid && changed.isEmpty && rows.length == prior.length) {
      return {'cursor': since, 'count': rows.length, 'unchanged': true};
    }
    _token = List.generate(
      3,
      (_) => _random.nextInt(1 << 24).toRadixString(36),
    ).join();
    _route = route;
    _rows = rows;
    final unique = <Object?, int>{};
    for (final item in maps) {
      unique.update(item['key'], (n) => n + 1, ifAbsent: () => 1);
    }
    final uniqueKeys = <int, String>{};
    final refIndices = <int>[];
    for (var i = 0; i < maps.length; i++) {
      final key = maps[i]['key'];
      if (key is String && key.isNotEmpty && unique[key] == 1) {
        uniqueKeys[i] = key;
        refIndices.add(i);
      }
    }
    _uniqueKeyByIndex = uniqueKeys;
    return {
      'cursor': _token, 'count': rows.length,
      if (!valid) 'full': true,
      // Indexes are stable only within a given revision. The agent combines
      // the new cursor with any still-eligible index after applying a delta.
      'controls': [
        for (final i in changed)
          {
            'index': i,
            ...(Map.of(maps[i])..removeWhere(
              (k, _) => compact && (k == 'source' || k == 'bounds'),
            )),
          },
      ],
      'refIndices': refIndices,
      if (!valid)
        'note':
            'Tap ref "cursor:index" for refIndices. Apply changed indexes and trim to count.',
    };
  }

  Map<String, String>? resolve(String ref) {
    final parts = ref.split(':');
    if (parts.length != 2 || parts.first != _token) return null;
    final i = int.tryParse(parts.last);
    if (i == null || i < 0 || i >= _rows.length) return null;
    final key = _uniqueKeyByIndex[i];
    if (key == null) return null;
    return {'key': key, 'guardRow': _rows[i], 'guardRoute': _route ?? ''};
  }
}
