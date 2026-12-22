part of 'project_intelligence.dart';

// Observe literal roles in the existing token stream. Keep bounded, normalized
// values only. Neither widget text nor arbitrary expressions leave the index.
typedef _Observation = ({String file, int line, String? value});
typedef _Rule = ({String role, String category});

class _Conventions {
  final _samples = <_Rule, List<_Observation>>{};
  int count = 0;
  bool truncated = false;

  void add(_Rule key, _Observation example) {
    if (count >= 12000) {
      truncated = true;
      return;
    }
    count++;
    (_samples[key] ??= []).add(example);
  }

  List<_Json> select(String? focus, Map? spec) {
    if (truncated) return [];
    final folder = focus == null ? null : p.posix.dirname(focus);
    final candidates = <_Json>[];
    for (final MapEntry(:key, :value) in _samples.entries) {
      if (spec?.containsKey(key.category) == true) continue;
      final local = value.where((v) => v.file == focus).toList();
      final nearby = folder == null
          ? <_Observation>[]
          : value.where((v) => p.posix.dirname(v.file) == folder).toList();
      for (final (scope, samples, minFiles) in [
        if (focus != null) ('file', local, 1),
        if (folder != null) ('folder', nearby, 2),
        if (focus == null || nearby.isNotEmpty) ('app', value, 3),
      ]) {
        if (samples.length < 3) continue;
        final counts = <String, int>{};
        for (final sample in samples) {
          final token = sample.value;
          if (token != null) counts[token] = (counts[token] ?? 0) + 1;
        }
        // Keep dynamic expressions in the denominator. A split local vote
        // cannot be resolved by borrowing a more popular style from outside.
        final winner = counts.entries
            .where((v) => v.value * 4 >= samples.length * 3)
            .firstOrNull;
        if (winner == null) break;
        if (local.any((v) => v.value != winner.key) && scope != 'file') break;
        if (scope == 'app' && nearby.any((v) => v.value != winner.key)) break;
        final matches = samples.where((v) => v.value == winner.key);
        final files = matches.map((v) => v.file).toSet();
        if (files.length < minFiles) continue;
        final source =
            matches.where((v) => v.file == focus).firstOrNull ?? matches.first;
        candidates.add({
          'role': key.role,
          'value': winner.key,
          'scope': scope,
          'matches': winner.value,
          'observed': samples.length,
          'files': files.length,
          'at': '${source.file}:${source.line}',
        });
        break;
      }
    }
    const order = ['file', 'folder', 'app'];
    candidates.sort((a, b) {
      for (final diff in [
        order.indexOf(a['scope']).compareTo(order.indexOf(b['scope'])),
        (b['files'] as int).compareTo(a['files']),
        (b['matches'] as int).compareTo(a['matches']),
      ]) {
        if (diff != 0) return diff;
      }
      return (a['role'] as String).compareTo(b['role']);
    });
    final result = <_Json>[];
    var budget = 850;
    for (final item in candidates.take(5)) {
      budget -= jsonEncode(item).length + 1;
      if (budget < 0) break;
      result.add(item);
    }
    return result;
  }
}

const _roleWidgets = {
  'Column',
  'Row',
  'ListView',
  'Wrap',
  'Padding',
  'Container',
  'Card',
  'ListTile',
  'AppBar',
  'SliverAppBar',
  'AlertDialog',
  'InputDecoration',
  'TextField',
  'TextFormField',
  'Icon',
  'ToggleButtons',
  'ClipRRect',
  'GridView',
};
final _textRole = RegExp(
  r'^(?:display|headline|title|body|label)(?:Small|Medium|Large)$',
);
final _schemeRole = RegExp(
  r'^(?:on)?(?:primary|secondary|tertiary|error|surface|inverseSurface)(?:Container|Variant|ContainerLow|ContainerHigh|ContainerLowest|ContainerHighest)?$',
  caseSensitive: false,
);
final _weight = RegExp(r'^(?:w[1-9]00|normal|bold)$');

// Match only direct argument edges. Skip nested calls in constant time and
// stop at unknown expressions. This is a source survey, never a layout gate.
extension _Styles on _FileIndex {
  int _start(int i) => w(i) == 'const' || w(i) == 'new' ? i + 1 : i;
  bool _ends(int i) => w(i) == ',' || w(i) == ')' || w(i) == ']';

  int? _callAt(int? i, String type) {
    if (i == null) return null;
    final start = _start(i);
    final end = closes[start + 1];
    return w(start) == type &&
            w(start + 1) == '(' &&
            end != null &&
            _ends(end + 1)
        ? start + 1
        : null;
  }

  // The argument list is already paired by the index. Ignore fields of
  // nested builders, callbacks, list items and interpolated strings.
  int? _slot(int? open, String field) {
    if (open == null) return null;
    final end = closes[open] ?? open;
    var steps = 0;
    for (var j = open + 1; j < end && steps++ < 160; j = (closes[j] ?? j) + 1) {
      if (w(j) == field &&
          w(j + 1) == ':' &&
          (j == open + 1 || w(j - 1) == ','))
        return j + 2;
    }
    return null;
  }

  num? _numberAt(int? i) {
    if (i == null || !_ends(i + 1)) return null;
    final n = num.tryParse(w(i));
    if (n == null || !n.isFinite || n < 0 || n > 128) return null;
    return n == n.round() ? n.round() : n;
  }

  String? _padding(int i) {
    final start = _start(i);
    final open = start + 3;
    final end = closes[open];
    if (w(start) != 'EdgeInsets' ||
        w(start + 1) != '.' ||
        w(open) != '(' ||
        end == null ||
        !_ends(end + 1))
      return null;
    final kind = w(start + 2);
    if (kind == 'all') {
      final n = _numberAt(open + 1);
      return n == null ? null : '[$n,$n,$n,$n]';
    }
    if (kind != 'symmetric' && kind != 'only') return null;
    final sides = kind == 'only'
        ? ['left', 'top', 'right', 'bottom']
        : ['horizontal', 'vertical', 'horizontal', 'vertical'];
    final values = <String, num>{};
    for (var j = open + 1; j < end; j += 4) {
      final n = _numberAt(j + 2);
      if (n == null || !sides.contains(w(j)) || w(j + 1) != ':') return null;
      values[w(j)] = n;
    }
    return jsonEncode([for (final side in sides) values[side] ?? 0]);
  }

  String? _textStyle(int i) {
    final open = _callAt(i, 'TextStyle');
    if (open != null) {
      final size = _numberAt(_slot(open, 'fontSize'));
      if (size == null || size == 0) return null;
      final weight = _slot(open, 'fontWeight');
      if (weight == null) return '${size}sp';
      if (w(weight) != 'FontWeight' ||
          w(weight + 1) != '.' ||
          !_weight.hasMatch(w(weight + 2)) ||
          !_ends(weight + 3))
        return null;
      return '${size}sp ${w(weight + 2)}';
    }
    return _theme(i, 'textTheme', _textRole);
  }

  String? _theme(int i, String group, RegExp allowed) {
    if (w(i) == 'Theme' &&
        w(i + 1) == '.' &&
        w(i + 2) == 'of' &&
        w(i + 3) == '(' &&
        w(i + 5) == ')' &&
        w(i + 6) == '.')
      i += 7;
    if (w(i) != group ||
        w(i + 1) != '.' ||
        !allowed.hasMatch(w(i + 2)) ||
        !_ends(i + 3))
      return null;
    return '$group.${w(i + 2)}';
  }

  String? _radius(int i) {
    final start = _start(i);
    if (w(start) != 'BorderRadius' ||
        w(start + 1) != '.' ||
        w(start + 2) != 'circular' ||
        w(start + 3) != '(' ||
        closes[start + 3] == null ||
        !_ends(closes[start + 3]! + 1))
      return null;
    return _dp(start + 4);
  }

  String? _dp(int i) {
    final n = _numberAt(i);
    return n == null ? null : '${n}dp';
  }

  void observe(int i, String name) {
    final open = w(i + 1) == '(' ? i + 1 : i + 3;
    if (closes[open] == null ||
        !unit.hasFlutterUi ||
        unit.symbols.contains(name))
      return;
    void record(
      String property,
      String category,
      int? arg,
      String? Function(int) read,
    ) {
      if (arg == null || arg >= words.length) return;
      index.conventions.add(
        (role: '$name.$property', category: category),
        (file: path, line: words[arg].line, value: read(arg)),
      );
    }

    void style(String property, int? text) {
      record(
        property,
        'fontSizes',
        _slot(_callAt(text, 'Text'), 'style'),
        _textStyle,
      );
    }

    if (name == 'Row' || name == 'Column' || name == 'Wrap') {
      record('spacing', 'spacing', _slot(open, 'spacing'), _dp);
      if (name == 'Wrap')
        record('runSpacing', 'spacing', _slot(open, 'runSpacing'), _dp);
      final children = _slot(open, 'children');
      if (children == null) return;
      var list = _start(children);
      if (w(list) == '<' && w(list + 1) == 'Widget' && w(list + 2) == '>')
        list += 3;
      if (w(list) != '[' || closes[list] == null) return;
      final first = _callAt(list + 1, 'Text');
      if (first == null) return;
      style('firstText', list + 1);
      final end = closes[first]!;
      if (w(end + 1) != ',' || end + 2 >= closes[list]!) return;
      final gap = _callAt(end + 2, 'SizedBox');
      if (name != 'Wrap' && gap != null && _slot(gap, 'child') == null) {
        record(
          'afterFirstText',
          'spacing',
          _slot(gap, name == 'Row' ? 'width' : 'height'),
          _dp,
        );
      }
      return;
    }
    if (const {
      'AppBar',
      'SliverAppBar',
      'ListTile',
      'AlertDialog',
    }.contains(name)) {
      style('title', _slot(open, 'title'));
      if (name == 'ListTile') style('subtitle', _slot(open, 'subtitle'));
    }
    if (name == 'TextField' || name == 'TextFormField') {
      record('style', 'fontSizes', _slot(open, 'style'), _textStyle);
    }
    final color = switch (name) {
      'InputDecoration' => 'fillColor',
      'AlertDialog' || 'AppBar' || 'SliverAppBar' => 'backgroundColor',
      'Icon' || 'Container' || 'Card' => 'color',
      _ => null,
    };
    if (color != null)
      record(
        color,
        'colors',
        _slot(open, color),
        (i) => _theme(i, 'colorScheme', _schemeRole),
      );
    if (name == 'Icon') {
      record('size', 'size', _slot(open, 'size'), _dp);
      return;
    }
    for (final key in ['padding', 'margin', 'contentPadding', 'titlePadding']) {
      record('${key}LTRB', 'spacing', _slot(open, key), _padding);
    }
    if (name == 'InputDecoration') {
      final border = _callAt(_slot(open, 'border'), 'OutlineInputBorder');
      record('border.radius', 'radii', _slot(border, 'borderRadius'), _radius);
    } else if (name == 'Container') {
      final decoration = _callAt(_slot(open, 'decoration'), 'BoxDecoration');
      record('radius', 'radii', _slot(decoration, 'borderRadius'), _radius);
    } else if (name == 'AlertDialog' || name == 'Card') {
      final shape = _callAt(_slot(open, 'shape'), 'RoundedRectangleBorder');
      record('radius', 'radii', _slot(shape, 'borderRadius'), _radius);
    } else {
      record('radius', 'radii', _slot(open, 'borderRadius'), _radius);
    }
  }
}
