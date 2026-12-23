import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'hit_test_utils.dart';

/// How many complete slots fit at the start of the checkpoint's own grid.
/// Uses the existing layout. Never scroll, build a cell or count cached
/// children outside the viewport. This measures geometry, not occlusion.
Map<String, int>? gridCapacity(Element anchor) {
  Element? found;
  anchor.visitAncestorElements((parent) {
    if (parent.widget is! SliverGrid) return true;
    found = parent;
    return false;
  });
  final element = found;
  if (element == null) return null;
  final grid = element.renderObject;
  if (grid is! RenderSliverGrid ||
      !grid.attached ||
      grid.geometry == null ||
      grid.constraints.axisDirection != AxisDirection.down ||
      grid.constraints.scrollOffset != 0 ||
      grid.childCount > 128 ||
      grid.firstChild == null ||
      grid.indexOf(grid.firstChild!) != 0) {
    return null;
  }
  final total = switch ((element.widget as SliverGrid).delegate) {
    SliverChildListDelegate(:final children) => children.length,
    SliverChildBuilderDelegate(:final childCount) => childCount,
    _ => null,
  };
  if (total == null || total < 2) return null;
  var visible = 0;
  var seen = 0;
  element.debugVisitOnstageChildren((child) {
    if (++seen > 128) return;
    final box = child.renderObject;
    if (box is! RenderBox || !box.hasSize || box.parent != grid) return;
    final part = HitTestUtils.visibleBounds(child);
    if (part == null) return;
    final full = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    if (part.width >= full.width - .5 && part.height >= full.height - .5) {
      visible++;
    }
  });
  if (seen > 128 || seen == 0 || visible > total) return null;
  return {'visible': visible, 'total': total};
}
