part of 'composition_auditor.dart';

// Flutter's bundled Material widgets and package:material_ui have distinct
// runtime types. Project the matching public properties only. An unrelated
// class with the same name must never interrupt a screen audit.
bool _isListTile(Widget w) => w is ListTile || baseTypeNameOf(w) == 'ListTile';

bool _wrapsTile(Widget w, Widget tile) {
  if (w is Card) return identical(w.child, tile);
  if (baseTypeNameOf(w) != 'Card') return false;
  try {
    return identical((w as dynamic).child, tile);
  } on Object {
    return false;
  }
}

typedef _TileParts = ({
  Text title,
  Widget? subtitle,
  Widget? leading,
  Widget? trailing,
  bool singleTap,
});

_TileParts? _parts(Widget widget) {
  try {
    final dynamic tile = widget;
    if (tile.selected != false ||
        tile.enabled != true ||
        tile.isThreeLine == true ||
        tile.tileColor != null) {
      return null;
    }
    final title = tile.title;
    if (title is! Text || title.data == null) return null;
    return (
      title: title,
      subtitle: tile.subtitle as Widget?,
      leading: tile.leading as Widget?,
      trailing: tile.trailing as Widget?,
      singleTap: tile.onTap is VoidCallback && tile.onLongPress == null,
    );
  } on Object {
    return null;
  }
}

// Only compare a short visible run of matching, plain Material list tiles.
// Never copy labels into evidence or ask a lazy list for more children.
extension _ListReview on CompositionAuditor {
  void _collectTile(Element tile) {
    _tilesLeft--;
    Element? shell;
    var budget = 40;
    tile.visitAncestorElements((parent) {
      final w = parent.widget;
      if (shell == null && _wrapsTile(w, tile.widget)) shell = parent;
      if (w is SliverGrid || w is Row || w is Wrap || _isListTile(w)) {
        return false;
      }
      if (w is Column || w is SliverList || w is ListView) {
        (_lists[parent] ??= []).add((tile, shell));
        return false;
      }
      return --budget > 0;
    });
  }

  void _reviewLists() {
    for (final entries in _lists.values) {
      if (entries.length < 3) continue;
      final rows = <_Tile>[];
      for (final (element, shell) in entries) {
        final bounds = _bounds(element);
        if (bounds == null || !_fullyVisible(element, bounds)) continue;
        final tile = _parts(element.widget);
        if (tile == null) {
          _reviewRun(rows);
          rows.clear();
          continue;
        }
        final row = _Tile(element, bounds, shell, tile);
        if (rows.isNotEmpty && !row.follows(rows.last)) {
          _reviewRun(rows);
          rows.clear();
        }
        rows.add(row);
      }
      _reviewRun(rows);
    }
  }

  void _reviewRun(List<_Tile> rows) {
    if (rows.length < 3) return;
    final first = rows.first;
    if (rows.length >= 4 && rows.every((r) => r.simpleCard)) {
      var extra = 0.0;
      for (final row in rows) {
        final outer = _bounds(row.shell!);
        if (outer == null || !_fullyVisible(row.shell!, outer)) {
          extra = 0;
          break;
        }
        extra += outer.height - row.bounds.height;
      }
      if (extra >= 24) {
        _suggest(
          'cardStack',
          first.shell!,
          '${rows.length} single-action cards add ${_dp(extra)}dp around ListTiles. Compare a shared surface with dividers.',
        );
      }
    }
    for (final row in rows) {
      if (!row.resolveLabels()) return;
    }
    final title = first.title!;
    final style = _type(title)!;
    final subtitle = first.subtitle == null ? null : _type(first.subtitle!);
    // A larger subtitle can be intentional (e.g. the value of a metric).
    // Require a strong, repeated difference and no competing color cue.
    if (subtitle != null &&
        (style == subtitle ||
            subtitle.size >= style.size + 2 &&
                subtitle.weight >= style.weight ||
            subtitle.size == style.size &&
                subtitle.weight >= style.weight + 200) &&
        rows.every(
          (row) =>
              _type(row.title!) == style &&
              row.subtitle != null &&
              _type(row.subtitle!) == subtitle &&
              row.sameInk,
        )) {
      final role = first.element.widget is ListTile
          ? _suggestRole(title, subtitle)
          : '. Compare the local title and body styles.';
      final details = style == subtitle
          ? 'list titles and subtitles share ${_describe(style)} and color'
          : 'list subtitles ${_describe(subtitle)} outweigh titles ${_describe(style)} in the same color. Check which should lead';
      _suggest('weakHierarchy', title, '${rows.length} $details$role');
    }
    if (rows.length < 4) return;
    if (first.tile.leading != null) {
      final width = first.iconWidth;
      if (width == null ||
          !rows.every(
            (r) => r.iconWidth != null && (r.iconWidth! - width).abs() < 0.5,
          )) {
        return;
      }
    }
    final starts = [for (final row in rows) row.start];
    starts.sort();
    final common = starts[starts.length ~/ 2];
    final outliers = rows.where((r) => (r.start - common).abs() > 0.5);
    final odd = outliers.singleOrNull;
    if (odd == null) return;
    final shift = (odd.start - common).abs();
    if (shift < 3 || shift > 16) return;
    _suggest(
      'rowAlignment',
      odd.element,
      'ListTile title starts ${_dp(odd.start)}dp in, ${rows.length - 1} peers use ${_dp(common)}dp. Check directional contentPadding.',
    );
  }
}

class _Tile {
  _Tile(this.element, this.bounds, this.shell, this.tile);
  final Element element;
  final Rect bounds;
  final Element? shell;
  final _TileParts tile;
  late final rtl = Directionality.maybeOf(element) == TextDirection.rtl;
  Element? title, subtitle;
  late final double start;
  double? iconWidth;

  bool follows(_Tile previous) {
    final gap = bounds.top - previous.bounds.bottom;
    return gap >= -0.5 &&
        gap <= 24 &&
        (bounds.left - previous.bounds.left).abs() < .5 &&
        (bounds.right - previous.bounds.right).abs() < .5 &&
        (bounds.height - previous.bounds.height).abs() < .5 &&
        rtl == previous.rtl &&
        element.widget.runtimeType == previous.element.widget.runtimeType &&
        tile.leading.runtimeType == previous.tile.leading.runtimeType &&
        tile.trailing.runtimeType == previous.tile.trailing.runtimeType &&
        tile.subtitle.runtimeType == previous.tile.subtitle.runtimeType &&
        (shell == null) == (previous.shell == null);
  }

  bool get simpleCard =>
      shell != null &&
      tile.subtitle == null &&
      tile.singleTap &&
      (tile.leading == null || tile.leading is Icon) &&
      (tile.trailing == null || tile.trailing is Icon);

  bool resolveLabels() {
    var budget = 96;
    void visit(Element child) {
      if (--budget < 0) return;
      final w = child.widget;
      if (identical(w, tile.title)) {
        title = child;
      } else if (identical(w, tile.subtitle)) {
        subtitle = child;
      } else if (w is Icon && identical(w, tile.leading)) {
        final rect = _bounds(child);
        if (rect != null && _fullyVisible(child, rect)) iconWidth = rect.width;
      } else if (w is! Text && w is! Icon && w is! ListTile) {
        child.debugVisitOnstageChildren(visit);
      }
    }

    element.debugVisitOnstageChildren(visit);
    if (budget < 0 || title == null || _type(title!) == null) return false;
    final box = _bounds(title!);
    if (box == null || !_fullyVisible(title!, box)) return false;
    start = rtl ? bounds.right - box.right : box.left - bounds.left;
    return start.isFinite;
  }

  bool get sameInk {
    final box = _bounds(subtitle!);
    if (box == null || !_fullyVisible(subtitle!, box)) return false;
    final a = (title!.renderObject as RenderParagraph).text.style;
    final b = (subtitle!.renderObject as RenderParagraph).text.style;
    return a != null &&
        b != null &&
        a.color != null &&
        a.color == b.color &&
        a.fontFamily == b.fontFamily &&
        a.fontStyle == b.fontStyle &&
        a.letterSpacing == b.letterSpacing &&
        a.decoration == b.decoration;
  }
}
