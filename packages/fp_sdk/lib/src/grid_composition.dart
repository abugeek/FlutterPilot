part of 'composition_auditor.dart';

// A sampled icon/caption layout, not an estimate of painted pixel area.
// Inspect only the authored two-part column. Stop at unknown wrappers,
// badges, buttons or custom content rather than guessing what they paint.
typedef _GridCell = ({
  Element column,
  Rect slot,
  Rect icon,
  double contentHeight,
  Type iconType,
});

Element? _cellPart(Element part) {
  for (var i = 0; i < 12; i++) {
    final widget = part.widget;
    if (widget is Text ||
        widget is Icon ||
        widget is Image ||
        baseTypeNameOf(widget) == 'SvgPicture') {
      return part;
    }
    if (widget is Hero) {
      // Follow the declared child across Flutter's offstage/animation
      // wrappers. A placeholder during a flight has no matching child.
      Element? found;
      var budget = 16;
      void find(Element child) {
        if (--budget < 0 || found != null) return;
        if (identical(child.widget, widget.child)) {
          found = child;
        } else {
          child.debugVisitOnstageChildren(find);
        }
      }

      part.debugVisitOnstageChildren(find);
      if (found == null) return null;
      part = found!;
      continue;
    }
    if (widget is! Flexible &&
        widget is! Align &&
        widget is! SizedBox &&
        widget is! Padding &&
        widget is! KeyedSubtree &&
        widget is! RepaintBoundary) {
      return null;
    }
    Element? next;
    var count = 0;
    part.debugVisitOnstageChildren((child) {
      next = child;
      count++;
    });
    if (count != 1) return null;
    part = next!;
  }
  return null;
}

_GridCell? _measureCell(Element column) {
  final parts = <Element>[];
  column.debugVisitOnstageChildren(parts.add);
  if (parts.length != 2) return null;
  final icon = _cellPart(parts.first);
  final caption = _cellPart(parts.last);
  if (icon == null ||
      icon.widget is Text ||
      caption == null ||
      _type(caption) == null) {
    return null;
  }
  final text = (caption.widget as Text).data;
  final paragraph = caption.renderObject as RenderParagraph;
  if (text == null || text.length > 128 || paragraph.didExceedMaxLines) {
    return null;
  }
  final slot = _bounds(column);
  final image = _bounds(icon);
  final label = _bounds(caption);
  if (slot == null ||
      image == null ||
      label == null ||
      !_fullyVisible(column, slot) ||
      !_fullyVisible(icon, image) ||
      !_fullyVisible(caption, label) ||
      image.height < 16 ||
      image.bottom > label.top + 0.5 ||
      image.top < slot.top - .5 ||
      label.bottom > slot.bottom + .5 ||
      (paragraph.size.height - label.height).abs() > .5) {
    return null;
  }
  // Expanded can stretch the paragraph's box to the bottom of the tile.
  // Measure the laid-out lines, not that extra empty height.
  final lines = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: text.length),
  );
  if (lines.isEmpty) return null;
  var bottom = 0.0;
  for (final line in lines) {
    if (line.bottom > bottom) bottom = line.bottom;
  }
  if (!bottom.isFinite || bottom <= 0 || bottom > label.height + 0.5) {
    return null;
  }
  return (
    column: column,
    slot: slot,
    icon: image,
    contentHeight: label.top + bottom - image.top,
    iconType: icon.widget.runtimeType,
  );
}

extension _GridReview on CompositionAuditor {
  void _collectCell(Element column) {
    _cellsLeft--;
    var budget = 32;
    column.visitAncestorElements((ancestor) {
      final w = ancestor.widget;
      if (w is SliverGrid) {
        (_cells[ancestor] ??= []).add(column);
        return false;
      }
      return --budget > 0 &&
          w is! Flex &&
          w is! Stack &&
          w is! SliverList &&
          w is! Wrap;
    });
  }

  void _reviewGrids() {
    for (final entry in _cells.entries) {
      if (entry.value.length < 4) continue;
      final grid = entry.key.renderObject;
      if (grid is! RenderSliverGrid ||
          !grid.attached ||
          grid.geometry == null ||
          grid.constraints.scrollOffset != 0 ||
          grid.constraints.axisDirection != AxisDirection.down) {
        continue;
      }
      final widget = entry.key.widget as SliverGrid;
      final delegate = widget.gridDelegate;
      if (delegate.runtimeType != SliverGridDelegateWithFixedCrossAxisCount &&
          delegate.runtimeType != SliverGridDelegateWithMaxCrossAxisExtent) {
        continue;
      }
      final layout = delegate.getLayout(grid.constraints);
      if (layout is! SliverGridRegularTileLayout ||
          layout.crossAxisCount < 2 ||
          layout.childMainAxisExtent < 48 ||
          layout.mainAxisStride <= 0) {
        continue;
      }
      final columns = layout.crossAxisCount;
      final gap = layout.mainAxisStride - layout.childMainAxisExtent;
      final height = grid.geometry!.paintExtent;
      if (!height.isFinite || !layout.mainAxisStride.isFinite) continue;
      final rows = ((height + gap + .5) / layout.mainAxisStride).floor();
      if (rows < 2 || rows * columns > entry.value.length) continue;
      final cells = <_GridCell>[];
      for (final element in entry.value) {
        final cell = _measureCell(element);
        if (cell != null) cells.add(cell);
      }
      if (cells.length != columns * rows) continue;
      final first = cells.first;
      // Require exactly one matching column for each visible full slot.
      final origin = MatrixUtils.transformPoint(
        grid.getTransformTo(null),
        Offset.zero,
      );
      final occupied = <(int, int)>{};
      if (!origin.isFinite ||
          !layout.crossAxisStride.isFinite ||
          layout.crossAxisStride <= 0 ||
          !cells.every((cell) {
            final delta = cell.slot.topLeft - origin;
            final x = (delta.dx / layout.crossAxisStride).round();
            final y = (delta.dy / layout.mainAxisStride).round();
            return x >= 0 &&
                x < columns &&
                y >= 0 &&
                y < rows &&
                occupied.add((x, y)) &&
                (delta.dx - x * layout.crossAxisStride).abs() <= .5 &&
                (delta.dy - y * layout.mainAxisStride).abs() <= .5 &&
                (cell.slot.width - layout.childCrossAxisExtent).abs() <= .5 &&
                (cell.slot.height - layout.childMainAxisExtent).abs() <= .5 &&
                cell.iconType == first.iconType &&
                (cell.icon.height - first.icon.height).abs() <= .5;
          })) {
        continue;
      }
      final shifts = [
        for (final c in cells) c.icon.center.dx - c.slot.center.dx,
      ];
      final shifted = shifts.indexWhere((dx) => dx.abs() > 1);
      if (shifted >= 0) {
        final dx = shifts[shifted];
        if (dx.abs() >= 4 &&
            dx.abs() <= 16 &&
            shifts.where((x) => x.abs() > 1).length == 1 &&
            cells.every((c) => (c.icon.width - first.icon.width).abs() <= .5)) {
          final delta = cells[shifted].slot.topLeft - origin;
          final row = (delta.dy / layout.mainAxisStride).round() + 1;
          final column = (delta.dx / layout.crossAxisStride).round() + 1;
          _suggest(
            'gridAlignment',
            cells[shifted].column,
            'Row $row, column $column from the left has an icon ${_dp(dx.abs())}dp ${dx < 0 ? "left" : "right"} of center. ${cells.length - 1} peers are centered. Check the icon wrapper.',
          );
        }
      }
      final total = switch (widget.delegate) {
        SliverChildListDelegate(:final children) => children.length,
        SliverChildBuilderDelegate(:final childCount) => childCount,
        _ => null,
      };
      if (total == null || total < (rows + 1) * columns) continue;
      var used = 0.0;
      for (final c in cells) {
        if (c.contentHeight > used) used = c.contentHeight;
      }
      final extent = layout.childMainAxisExtent;
      final target = ((height - rows * gap) / (rows + 1)).floor();
      // Leave at least 12dp above and below the tallest measured group.
      // Do not claim unseen labels or a new flex split will still fit.
      if (used <= extent * .60 && target >= used + 24 && target >= 48) {
        _suggest(
          'gridSpace',
          first.column,
          '${cells.length} tiles use up to ${_dp(used)}dp of ${_dp(extent)}dp for icon and caption. Try ${target}dp rows for ${rows + 1} visible rows instead of $rows. Recheck long captions and large text.',
        );
      }
    }
  }
}
