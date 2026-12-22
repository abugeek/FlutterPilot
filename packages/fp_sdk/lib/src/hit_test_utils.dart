import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'soft_keyboard.dart';
import 'primary_view.dart';
import 'type_names.dart';

/// Utilities for verifying widget hittability and occlusion.
class HitTestUtils {
  /// The marker every route puts around its page; `isCurrent` is false
  /// once another route (a dialog, a sheet, a pushed page) is on top.
  static bool isRouteBelowTop(Widget widget) {
    if (isSecondaryView(widget)) return true;
    if (widget is! InheritedWidget ||
        typeNameOf(widget) != '_ModalScopeStatus') {
      return false;
    }
    try {
      return (widget as dynamic).isCurrent == false;
    } catch (_) {
      return false;
    }
  }

  static bool _hidden(RenderObject node) =>
      (node is RenderOpacity && node.opacity == 0) ||
      (node is RenderAnimatedOpacity && node.opacity.value == 0) ||
      (node is RenderOffstage && node.offstage);

  /// Geometry, paint clips and opacity, independent of whether a label
  /// receives taps. A partly visible widget can be viewed but its centre may
  /// still be unreachable. Flutter only exposes *approximate* paint clips.
  static bool isElementVisible(Element element) =>
      visibleBounds(element) != null;

  /// The visible part of a render box after viewport and ancestor clips.
  /// Overlapping siblings can still intercept taps. Test those separately.
  static Rect? visibleBounds(Element element) => _paintBounds(element, false);

  /// A laid-out onstage box lost entirely to a paint or screen clip. Exclude
  /// zero opacity, offstage, degenerate transforms and missing geometry.
  static bool fullyClipped(Element element) =>
      _paintBounds(element, true)?.isEmpty == true;

  /// Only attribute occlusion to the IME if a painted part would be in
  /// the viewport with the same clips and no keyboard. An offscreen row
  /// below a scrollable clip is not evidence of keyboard interference.
  static bool behindKeyboard(Element element, {required bool actionable}) {
    final view =
        element.findAncestorWidgetOfExactType<View>()?.view ??
        WidgetsBinding.instance.platformDispatcher.implicitView;
    final top = SoftKeyboard.top(view);
    if (top == null) return false;
    final bounds = _paintBounds(element, false, ignoreKeyboard: true);
    if (bounds == null) return false;
    if (bounds.top >= top) return true;
    if (!actionable) return false;
    final box = element.renderObject as RenderBox;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    return bounds.contains(center) && center.dy >= top;
  }

  static Rect? _paintBounds(
    Element element,
    bool keepClipped, {
    bool ignoreKeyboard = false,
  }) {
    final box = element.renderObject;
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return null;
    }
    final view =
        element.findAncestorWidgetOfExactType<View>()?.view ??
        WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return null;
    final size = view.physicalSize / view.devicePixelRatio;
    final screen = Rect.fromLTRB(
      0,
      0,
      size.width,
      ignoreKeyboard ? size.height : SoftKeyboard.top(view) ?? size.height,
    );
    var visible = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    if (!visible.isFinite || visible.isEmpty) return null;
    visible = visible.intersect(screen);
    if (!keepClipped && visible.isEmpty) return null;
    RenderObject child = box;
    while (true) {
      if (_hidden(child)) return null;
      final parent = child.parent;
      if (parent == null) return visible;
      final clip = parent.describeApproximatePaintClip(child);
      if (clip != null && clip.isFinite) {
        visible = visible.intersect(
          MatrixUtils.transformRect(parent.getTransformTo(null), clip),
        );
        if (!visible.isFinite || (!keepClipped && visible.isEmpty)) return null;
      }
      child = parent;
    }
  }

  /// Checks if the [element] can receive pointer events.
  ///
  /// Performs a hit test at the center of the element and checks whether its
  /// render object appears in the hit test path. Elements behind modal
  /// barriers, [AbsorbPointer], [IgnorePointer], or offscreen will return false.
  static bool isElementHittable(Element element) {
    final renderObject = element.renderObject;
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return false;
    }

    return isElementHittableAt(element, renderObject.size.center(Offset.zero));
  }

  /// Checks if the [element] can receive pointer events at [localPoint].
  ///
  /// [localPoint] is in the element's own coordinate space.
  static bool isElementHittableAt(Element element, Offset localPoint) {
    final renderObject = element.renderObject;
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return false;
    }

    if (!renderObject.attached) {
      return false;
    }

    final view =
        element.findAncestorWidgetOfExactType<View>()?.view ??
        WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) {
      return false;
    }

    try {
      final absoluteOffset = renderObject.localToGlobal(localPoint);
      // A Flutter hit test alone can succeed through a system keyboard.
      final keyboardTop = SoftKeyboard.top(view);
      if (keyboardTop != null && absoluteOffset.dy >= keyboardTop) return false;
      final result = HitTestResult();
      WidgetsBinding.instance.hitTestInView(
        result,
        absoluteOffset,
        view.viewId,
      );

      for (final entry in result.path) {
        if (entry.target == renderObject) {
          // Opacity(0) can still receive pointer events.
          for (
            RenderObject? node = renderObject;
            node != null;
            node = node.parent
          ) {
            if (_hidden(node)) return false;
          }
          return true;
        }
      }

      return false;
    } catch (_) {
      return false;
    }
  }
}
