import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Whether [box] has its size and position. A layout error leaves the boxes
/// it did not reach waiting, and Flutter's getters assert on those.
bool isLaidOut(RenderBox box) {
  if (!box.attached || !box.hasSize) return false;
  var waiting = false;
  assert(() {
    waiting = box.debugNeedsLayout;
    return true;
  }());
  return !waiting;
}

extension OnstageChildren on Element {
  /// [debugVisitOnstageChildren] for a screen that may be broken: a viewport
  /// that never got a layout (a ListView with unbounded height, a call during
  /// a hot restart) makes Flutter's throw a null check error. Nothing in such
  /// a viewport is on screen, so its children are skipped.
  void visitOnstageChildren(ElementVisitor visitor) {
    final self = this;
    if (self is! RenderObjectElement ||
        (self.renderObject is! RenderAbstractViewport &&
            self.renderObject is! RenderSliver)) {
      debugVisitOnstageChildren(visitor);
      return;
    }
    // Collected first, so an error thrown by [visitor] is not taken for ours.
    final children = <Element>[];
    try {
      debugVisitOnstageChildren(children.add);
    } catch (_) {
      return;
    }
    children.forEach(visitor);
  }
}
