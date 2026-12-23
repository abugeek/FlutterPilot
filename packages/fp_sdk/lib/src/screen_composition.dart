part of 'composition_auditor.dart';

final _breaks = RegExp(r'[\r\n]');
final _shortWord = RegExp(r'^[A-Za-z]{5,40}$');

// A short word ending with an isolated letter usually needs a wider cell.
// Only compare single Latin letters. Skip ligatures with no selection box,
// deliberate breaks, punctuation and scripts with different wrap rules.
bool _orphanLetter(RenderParagraph paragraph, int end) {
  double? top(int index) {
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: index, extentOffset: index + 1),
    );
    return boxes.singleOrNull?.top;
  }

  final last = top(end - 1);
  final prior = top(end - 2);
  return last != null && prior != null && last > prior + 1;
}

// Check only plain app text on the existing design pass. Paragraph selection
// boxes are in local coordinates, so compare them with the paragraph's local
// height, even under a scale transform. No copy is returned or retained.
extension _ScreenReview on CompositionAuditor {
  void _reviewParagraph(Element element, Text widget) {
    final p = element.renderObject;
    if (p is! RenderParagraph || !p.attached || !p.hasSize || p.size.isEmpty) {
      return;
    }
    final text = widget.data;
    if (text == null || text.isEmpty || text.length > 2048) return;
    final type = _type(element);
    if (type == null) return;
    final size = p.size;
    // A tight Expanded or fixed-height tile can crop a second line even
    // when didExceedMaxLines is false. Avoid shaping or laying out a copy.
    final tight =
        p.constraints.maxHeight - size.height < 0.5 &&
        p.overflow != TextOverflow.visible;
    final cramped =
        size.width < type.size * 6 &&
        size.height >= type.size * 3 &&
        text.length >= 12 &&
        !text.contains(_breaks) &&
        !p.didExceedMaxLines;
    final wrappedWord =
        size.height >= type.size * 1.5 &&
        text.length <= 40 &&
        _shortWord.hasMatch(text) &&
        !p.didExceedMaxLines;
    if ((tight || cramped || wrappedWord) && _paragraphsLeft > 0) {
      _paragraphsLeft--;
      final boxes = p.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      );
      var bottom = 0.0;
      var lines = 0;
      for (final box in boxes) {
        if (box.bottom > bottom + 1) {
          bottom = box.bottom;
          lines++;
        }
      }
      if (tight && bottom > size.height + 2 && _bounds(element) != null) {
        final grid =
            element.findAncestorWidgetOfExactType<SliverGrid>() != null;
        _suggest(
          'textHeight',
          element,
          '${grid ? "grid caption" : "text"} needs ${_dp(bottom)}dp in ${_dp(size.height)}dp height at ${_dp(size.width)}dp wide. Allow room for ${lines == 1 ? 'one line' : 'all $lines lines'}.',
        );
      } else if (wrappedWord &&
          lines == 2 &&
          _orphanLetter(p, text.length) &&
          _bounds(element) != null) {
        _suggest(
          'narrowText',
          element,
          'Last letter wraps alone at ${_dp(size.width)}dp (${text.length}-letter word). Widen the label or change the column count.',
        );
      } else if (cramped && lines >= 4 && _bounds(element) != null) {
        _suggest(
          'narrowText',
          element,
          '$lines lines in ${_dp(size.width)}dp at ${_dp(type.size)}dp type. Check fixed widths and stack panes on small screens.',
        );
      }
    }
    if (text.length > 80 || _navLeft <= 0) return;
    final font = p.text.style!.fontSize!;
    final expected = element
        .getInheritedWidgetOfExactType<MediaQuery>()
        ?.data
        .textScaler
        .scale(font);
    if (expected == null || !expected.isFinite || expected < font * 1.2) return;
    // A FittedBox may silently undo the user's requested text enlargement.
    _navLeft--;
    var selectedButton = false;
    var remaining = 16;
    element.visitAncestorElements((ancestor) {
      final w = ancestor.widget;
      selectedButton =
          w is Semantics &&
              w.properties.button == true &&
              w.properties.selected != null ||
          w is NavigationBar ||
          w is NavigationRail ||
          w is BottomNavigationBar ||
          w is TabBar;
      return !selectedButton && --remaining > 0;
    });
    if (!selectedButton) return;
    final transform = p.getTransformTo(null);
    final scale =
        (MatrixUtils.transformPoint(transform, const Offset(0, 1)) -
                MatrixUtils.transformPoint(transform, Offset.zero))
            .distance;
    final painted = type.size * scale;
    if (!painted.isFinite ||
        painted > expected * 0.8 ||
        expected - painted < 2 ||
        _bounds(element) == null) {
      return;
    }
    _suggest(
      'smallNavigation',
      element,
      'selectable label paints at ${_dp(painted)}dp vs ${_dp(expected)}dp requested. Check textScaler and FittedBox.',
    );
  }

  void _collectField(Element field) {
    if (_fieldsLeft <= 0 || !_field(field)) return;
    _fieldsLeft--;
    var remaining = 16;
    field.visitAncestorElements((ancestor) {
      final w = ancestor.widget;
      if (w is Row || w is Wrap || w is SliverGrid || w is TextFormField) {
        return false;
      }
      if (w is Column || w is Form || w is ListView) {
        (_fields[ancestor] ??= []).add(field);
        return false;
      }
      return --remaining > 0;
    });
  }

  // Restrict inference to a single outlier in a stack of full-sized inputs.
  // OTP controls, intentional short fields and mixed columns have no default.
  void _reviewFields() {
    for (final fields in _fields.values) {
      if (fields.length < 3 || fields.length > 12) continue;
      final peers = <(Element, Rect)>[];
      for (final field in fields) {
        final box = _bounds(field);
        if (box == null || box.width < 144 || !_fullyVisible(field, box)) {
          continue;
        }
        peers.add((field, box));
      }
      if (peers.length < 3) continue;
      peers.sort((a, b) => a.$2.top.compareTo(b.$2.top));
      if ([
        for (var i = 1; i < peers.length; i++)
          peers[i].$2.top - peers[i - 1].$2.bottom,
      ].any((gap) => gap < 0 || gap > 64)) {
        continue;
      }
      double median(List<double> values) {
        values.sort();
        return values[values.length ~/ 2];
      }

      final left = median([for (final (_, r) in peers) r.left]);
      final right = median([for (final (_, r) in peers) r.right]);
      final outliers = peers
          .where(
            (e) =>
                (e.$2.left - left).abs() > 1 || (e.$2.right - right).abs() > 1,
          )
          .toList();
      if (outliers.length != 1) continue;
      final outlier = outliers.single;
      final (field, r) = outlier;
      final rtl = Directionality.maybeOf(field) == TextDirection.rtl;
      final start = rtl ? right - r.right : r.left - left;
      final end = rtl ? r.left - left : right - r.right;
      if (start.abs() > 32 ||
          end.abs() > 32 ||
          (start.abs() < 4 && end.abs() < 4)) {
        continue;
      }
      _suggest(
        'fieldAlignment',
        field,
        'stacked field ${peers.indexOf(outlier) + 1} insets differ from ${peers.length - 1} peers (start ${_dp(start)}dp, end ${_dp(end)}dp). Check directional padding.',
      );
    }
  }
}
