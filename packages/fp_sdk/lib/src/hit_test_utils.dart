import 'dart:ui' show FlutterView;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'soft_keyboard.dart';
import 'primary_view.dart';
import 'type_names.dart';

/// Utilities for verifying widget hittability and occlusion.
class HitTestUtils {
  /// Resolves the [FlutterView] for a [RenderObject] in O(1) via its
  /// [PipelineOwner.rootNode], avoiding an O(depth) Element ancestor walk.
  static FlutterView? viewOfRenderObject(RenderObject? ro) {
    final rootNode = ro?.owner?.rootNode;
    if (rootNode is RenderView) return rootNode.flutterView;
    return WidgetsBinding.instance.platformDispatcher.implicitView;
  }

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
  static Rect? visibleBounds(Element element) =>
      _paintBounds(element, false)?.visible;

  /// Both the full transformed bounds and clipped visible bounds in a single
  /// O(depth) pass with one [Matrix4], returning null when hidden or clipped
  /// out of view.
  static ({Rect full, Rect visible})? boundsAndVisible(
    Element element, {
    bool ignoreKeyboard = false,
  }) => _paintBounds(element, false, ignoreKeyboard: ignoreKeyboard);

  /// A laid-out onstage box lost entirely to a paint or screen clip. Exclude
  /// zero opacity, offstage, degenerate transforms and missing geometry.
  static bool fullyClipped(Element element) =>
      _paintBounds(element, true)?.visible.isEmpty == true;

  /// Only attribute occlusion to the IME if a painted part would be in
  /// the viewport with the same clips and no keyboard. An offscreen row
  /// below a scrollable clip is not evidence of keyboard interference.
  static bool behindKeyboard(Element element, {required bool actionable}) {
    final view = viewOfRenderObject(element.renderObject);
    final top = SoftKeyboard.top(view);
    if (top == null) return false;
    final result = _paintBounds(element, false, ignoreKeyboard: true);
    if (result == null) return false;
    final bounds = result.visible;
    if (bounds.top >= top) return true;
    if (!actionable) return false;
    final center = result.full.center;
    return bounds.contains(center) && center.dy >= top;
  }

  static ({Rect full, Rect visible})? _paintBounds(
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
    final view = viewOfRenderObject(box);
    if (view == null) return null;

    // Pass 1 (bottom-up): bail immediately on hidden/offstage ancestors and
    // record the chain plus any approximate paint clips.
    final chain = <RenderObject>[];
    List<(int, Rect)>? clips;
    RenderObject? node = box;
    while (node != null) {
      if (_hidden(node)) return null;
      final index = chain.length;
      chain.add(node);
      final parent = node.parent;
      if (parent != null) {
        // A layout error above left it without a place on screen.
        if (parent is RenderBox && !parent.hasSize) return null;
        final clip = parent.describeApproximatePaintClip(node);
        if (clip != null && clip.isFinite) {
          (clips ??= []).add((index + 1, clip));
        }
      }
      node = parent;
    }

    // Flow shells resize the layout without resizing the engine surface.
    // Clip in the same logical coordinates as the transforms below.
    final root = chain.last;
    final size = root is RenderView
        ? root.size
        : view.physicalSize / view.devicePixelRatio;
    var clipBounds = Rect.fromLTRB(
      0,
      0,
      size.width,
      ignoreKeyboard ? size.height : SoftKeyboard.top(view) ?? size.height,
    );

    // Pass 2 (top-down): accumulate a single Matrix4 from root to box,
    // transforming each ancestor clip in O(1) as we pass it.
    // Match RenderObject.getTransformTo(null): skip RenderView's own
    // applyPaintTransform (chain.length - 1) so coordinates stay logical,
    // not multiplied by devicePixelRatio.
    final transform = Matrix4.identity();
    var clipCursor = clips == null ? -1 : clips.length - 1;
    final rootIndex = chain.length - 1;
    for (var i = rootIndex; i > 0; i--) {
      while (clipCursor >= 0 && clips![clipCursor].$1 == i) {
        final transformedClip = MatrixUtils.transformRect(
          transform,
          clips[clipCursor].$2,
        );
        clipBounds = clipBounds.intersect(transformedClip);
        if (!clipBounds.isFinite || (!keepClipped && clipBounds.isEmpty)) {
          return null;
        }
        clipCursor--;
      }
      if (i < rootIndex) {
        chain[i].applyPaintTransform(chain[i - 1], transform);
      }
    }

    final full = MatrixUtils.transformRect(transform, Offset.zero & box.size);
    if (!full.isFinite || full.isEmpty) return null;
    final visible = full.intersect(clipBounds);
    if (!visible.isFinite || (!keepClipped && visible.isEmpty)) return null;
    return (full: full, visible: visible);
  }

  /// Evidence for a failed hit test. A route below a dialog is often
  /// wrapped in a framework IgnorePointer during the transition.
  static String? pointerBlock(Element element) {
    var covered = false;
    element.visitAncestorElements((e) {
      covered = isRouteBelowTop(e.widget);
      return !covered;
    });
    if (covered) return 'blocked by another route (dialog, menu or page)';
    for (var node = element.renderObject; node != null; node = node.parent) {
      if (node is RenderIgnorePointer && node.ignoring) {
        return 'ignored by IgnorePointer';
      }
      if (node is RenderAbsorbPointer && node.absorbing) {
        return 'blocked by AbsorbPointer';
      }
      if (_hidden(node)) return 'hidden by an ancestor';
    }
    return null;
  }

  static String missedHit(Element element) {
    final block = pointerBlock(element);
    if (block != null) return block;
    if (behindKeyboard(element, actionable: true)) {
      return 'the on-screen keyboard covers it';
    }
    final bounds = _paintBounds(element, true, ignoreKeyboard: true);
    if (bounds != null && !bounds.visible.contains(bounds.full.center)) {
      return 'its center is clipped or outside the viewport';
    }
    return 'the center is blocked or does not receive pointer events';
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

    final view = viewOfRenderObject(renderObject);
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
