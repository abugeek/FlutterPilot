import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

// ignore: deprecated_member_use
import 'package:flutter/material.dart'
    show ButtonStyleButton, IconButton, TextField;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'ai_overlay_manager.dart';
import 'hit_test_utils.dart';
import 'primary_view.dart';
import 'preview_stub.dart' if (dart.library.io) 'preview_io.dart';
import 'screen_capture.dart';
import 'source_locator.dart';
import 'type_names.dart';
import 'onstage.dart';

/// Accessibility checks beyond tap-target size (ROADMAP §5.7), from what a
/// screen reader gets (the semantics tree) and what the user sees (pixels):
/// controls with no label, text below WCAG contrast, and a reading order
/// that jumps back up the screen.
class AccessibilityAuditor {
  /// WCAG 2.x AA: 4.5:1 for text, 3:1 for large text.
  static const double minContrast = 4.5;
  static const double minContrastLarge = 3.0;

  /// flutter_test's large-text rule: 18 logical px, or 14 bold.
  /// A single private-use code point, which is how an Icon is drawn.
  static bool isIconGlyph(String text) {
    final runes = text.runes.toList();
    if (runes.length != 1) return false;
    final r = runes.single;
    return (r >= 0xE000 && r <= 0xF8FF) || r >= 0xF0000;
  }

  static bool isLarge(double fontSize, bool bold) =>
      fontSize >= 18 || (bold && fontSize >= 14);

  static Future<Map<String, dynamic>> audit({bool preview = false}) async {
    final root = await _semanticsRoot();
    await _settle();
    final (ribbons, hasText) = _contrastTargets();
    // Keep disposal inside the timed operation so even a late image is
    // released. ReviewCondition can restore the layout if the raster stalls.
    final shot = preview || hasText
        ? await _screenPixels().timeout(const Duration(seconds: 5))
        : null;
    final contrast = shot == null
        ? (issues: const <String>[], underBanner: 0)
        : _lowContrast(shot, ribbons);
    final nodes = root == null ? const <_Node>[] : _inTraversalOrder(root);
    return {
      'unlabeled': _unlabeled(nodes),
      'lowContrast': contrast.issues,
      if (preview && shot != null)
        'conditionPreview': {
          ...previewBytes(shot.rgba),
          'width': shot.width,
          'height': shot.height,
          'scale': (primaryView?.devicePixelRatio ?? 1) * 0.5 / shot.pixelRatio,
        },
      if (contrast.underBanner > 0)
        'contrastSkippedUnderBanner': contrast.underBanner,
      'readingOrder': [
        for (final n in nodes.where((n) => n.actionable))
          '${n.name} (${n.rect.left.round()}, ${n.rect.top.round()})',
      ],
      'readingOrderJumps': readingOrderJumps(
        [for (final n in nodes.where((n) => n.actionable)) (n.name, n.rect)],
        rtl: nodes.any((n) => n.rtl),
        viewport: _viewport(),
      ),
      if (root == null)
        'semanticsNote':
            'The semantics tree was not built, so labels and reading order '
            'were not checked.',
    };
  }

  static SemanticsHandle? _handle;

  /// Tests must dispose every semantics handle they leave open.
  @visibleForTesting
  static void debugReleaseSemantics() {
    _handle?.dispose();
    _handle = null;
  }

  static Future<SemanticsNode?> _semanticsRoot() async {
    // Flutter builds semantics only while something asks for them (no
    // screen reader on desktop): keep them on once audited.
    if (_handle == null) {
      _handle = SemanticsBinding.instance.ensureSemantics();
      WidgetsBinding.instance.scheduleFrame();
      // A frame may never come (tests, a paused app): don't wait forever.
      await WidgetsBinding.instance.endOfFrame.timeout(
        const Duration(milliseconds: 500),
        onTimeout: () {},
      );
    }
    final id = primaryView?.viewId;
    for (final view in RendererBinding.instance.renderViews) {
      if (id != null && view.flutterView.viewId != id) continue;
      final root = view.owner?.semanticsOwner?.rootSemanticsNode;
      if (root != null) return root;
    }
    return null;
  }

  /// Nodes in the order a screen reader visits them, with global logical
  /// rects. Propagates accumulated [Matrix4] top-down in O(N).
  static List<_Node> _inTraversalOrder(SemanticsNode root) {
    final out = <_Node>[];
    final dpr =
        WidgetsBinding
            .instance
            .platformDispatcher
            .implicitView
            ?.devicePixelRatio ??
        1.0;
    final invDpr = 1.0 / dpr;
    void visit(SemanticsNode node, Matrix4? parentTransform) {
      // A node merged into its parent (an extended FAB's label, a
      // MergeSemantics group) is read as part of it, not on its own.
      if (node.isMergedIntoParent) return;
      final data = node.getSemanticsData();
      if (data.flagsCollection.isHidden) return;
      final own = node.transform;
      Matrix4? current;
      if (parentTransform == null) {
        current = own;
      } else if (own == null) {
        current = parentTransform;
      } else {
        current = parentTransform.multiplied(own);
      }
      if (node != root && !node.isInvisible) {
        final rect = current == null
            ? node.rect
            : MatrixUtils.transformRect(current, node.rect);
        out.add(
          _Node(
            node.id,
            data,
            Rect.fromLTRB(
              rect.left * invDpr,
              rect.top * invDpr,
              rect.right * invDpr,
              rect.bottom * invDpr,
            ),
          ),
        );
      }
      for (final child in node.debugListChildrenInOrder(
        DebugSemanticsDumpOrder.traversalOrder,
      )) {
        visit(child, current);
      }
    }

    visit(root, null);
    return out;
  }

  /// Unlabeled tappable nodes, grouped by the code that makes them (a
  /// list row repeats one widget).
  static List<String> _unlabeled(List<_Node> nodes) {
    final groups = <String, List<_Node>>{};
    final hints = <String, String>{};
    // Spatial bucket index over labeled nodes so twin detection is O(1) avg.
    Map<int, List<_Node>>? labeledBuckets;
    for (final n in nodes) {
      if (!n.actionable || n.labeled) continue;
      if (labeledBuckets == null) {
        labeledBuckets = {};
        for (final m in nodes) {
          if (!m.labeled) continue;
          final bx = m.rect.left.floor() >> 2;
          final by = m.rect.top.floor() >> 2;
          (labeledBuckets[(bx << 20) ^ by] ??= []).add(m);
        }
      }
      final source = _sourceOfNode(n) ?? '';
      final key = '${n.role}|$source';
      (groups[key] ??= []).add(n);
      // Over a labeled control with the same box: a wrapper (often a
      // GestureDetector for right-click or long-press) adds a silent stop.
      if (!hints.containsKey(key)) {
        final bx = n.rect.left.floor() >> 2;
        final by = n.rect.top.floor() >> 2;
        _Node? twin;
        outer:
        for (var dx = -1; dx <= 1; dx++) {
          for (var dy = -1; dy <= 1; dy++) {
            final bucket = labeledBuckets[((bx + dx) << 20) ^ (by + dy)];
            if (bucket == null) continue;
            for (final m in bucket) {
              if (m != n && _sameBox(m.rect, n.rect)) {
                twin = m;
                break outer;
              }
            }
          }
        }
        if (twin != null) {
          hints[key] =
              'It covers ${twin.name} (same box): an extra silent stop '
              'for screen readers. If the wrapper only adds a gesture, set '
              'excludeFromSemantics: true on it; otherwise give it a label.';
        }
      }
    }
    return [
      for (final MapEntry(:key, value: list) in groups.entries)
        () {
          final n = list.first;
          final at = list
              .take(3)
              .map((m) => '(${m.rect.left.round()}, ${m.rect.top.round()})')
              .join(', ');
          final source = key.substring(key.indexOf('|') + 1);
          return '${n.role}${list.length > 1 ? ' ×${list.length}' : ''} at '
              '$at${list.length > 3 ? ', …' : ''} '
              '${n.rect.width.round()}×${n.rect.height.round()} has no label: '
              'a screen reader only says "${n.role.toLowerCase()}". '
              '${source.isEmpty ? '' : 'Code: $source. '}'
              '${hints[key] ?? 'Add a tooltip (IconButton), semanticsLabel or '
                      'Semantics(label:).'}';
        }(),
    ];
  }

  static bool _sameBox(Rect a, Rect b) =>
      (a.left - b.left).abs() <= 1 &&
      (a.top - b.top).abs() <= 1 &&
      (a.right - b.right).abs() <= 1 &&
      (a.bottom - b.bottom).abs() <= 1;

  /// The app code behind a semantics node's tap: going up from what a tap
  /// at its center hits, the first render object that adds a tap or
  /// long-press action to this node (a GestureDetector adds its action to
  /// the enclosing node, often a list's per-row one), else the one that
  /// made the node; then the nearest app widget at or above its creator —
  /// `GestureDetector lib/ui/tile.dart:22:12`.
  static String? _sourceOfNode(_Node node) {
    if (!SourceLocator.available) return null;
    final binding = WidgetsBinding.instance;
    final viewId = binding.platformDispatcher.implicitView?.viewId;
    if (viewId == null) return null;
    final result = HitTestResult();
    binding.hitTestInView(result, node.rect.center, viewId);
    RenderObject? leaf;
    for (final entry in result.path) {
      if (entry.target is RenderObject) {
        leaf = entry.target as RenderObject;
        break;
      }
    }
    RenderObject? contributor;
    for (var ro = leaf; ro != null; ro = ro.parent) {
      final own = ro.debugSemantics;
      if (own != null && own.id != node.id) {
        // Belongs to a node below this one (e.g. the labeled tile).
        contributor = null;
        continue;
      }
      if (contributor == null && _addsTap(ro)) contributor = ro;
      if (own?.id != node.id) continue;
      final creator = (contributor ?? ro).debugCreator;
      if (creator is! DebugCreator) return null;
      final source = SourceLocator.nearestAppSource(creator.element);
      return source == null ? null : '${source.type} ${source.loc}';
    }
    return null;
  }

  static bool _addsTap(RenderObject ro) {
    final config = SemanticsConfiguration();
    try {
      // ignore: invalid_use_of_protected_member
      ro.describeSemanticsConfiguration(config);
    } catch (_) {
      return false;
    }
    return config.onTap != null || config.onLongPress != null;
  }

  /// Each on-screen text's contrast against what is behind it, from the
  /// rendered pixels: the most common color in its box is the background,
  /// the one contrasting most with it the text (antialiased edges contrast
  /// less than the glyph core). Handles opacity, images and themes alike.
  ///
  /// Text under a `Banner` ribbon ("DEBUG", an environment tag such as
  /// "LOCAL") is not checked: the ribbon is painted over it on purpose, and
  /// measured against the ribbon a navigation label read as 1.18:1. Those
  /// texts are counted in `underBanner` so the skip is visible.
  static ({List<String> issues, int underBanner}) _lowContrast(
    ScreenPixels shot,
    List<Rect> ribbons,
  ) {
    var underBanner = 0;
    // One line per code and colors: a list repeats the same Text per row.
    final issues = <String, (String, int)>{};
    var checked = 0;
    void visit(Element element) {
      if (checked >= 200) return;
      if (element.widget is AiOverlayMarker) return;
      // WCAG 1.4.3 exempts inactive components: a disabled button is
      // dimmed on purpose.
      if (_isDisabledControl(element.widget)) return;
      // A page under a dialog or sheet is dimmed by the barrier on purpose
      // and cannot be read or used until that closes.
      if (HitTestUtils.isRouteBelowTop(element.widget)) return;
      final ro = element.renderObject;
      if (element is RenderObjectElement &&
          ro is RenderParagraph &&
          isLaidOut(ro)) {
        // Content can extend past a scroll viewport or under the IME.
        // Pixels outside the clip belong to other surfaces, not this label.
        final rect = HitTestUtils.visibleBounds(element);
        if (rect != null) {
          final text = ro.text.toPlainText().trim();
          if (text.isNotEmpty && ribbons.any(rect.overlaps)) {
            underBanner++;
          } else if (text.isNotEmpty) {
            checked++;
            final color = ro.text.style?.color;
            final pair = dominantPair(
              shot,
              rect,
              textColor: color != null && color.a == 1
                  ? color.toARGB32()
                  : null,
            );
            if (pair != null) {
              final style = ro.text.style;
              final size = ro.textScaler.scale(style?.fontSize ?? 14);
              final bold = (style?.fontWeight?.value ?? 400) >= 700;
              // An icon is one glyph from a private-use code point: a
              // graphic, which WCAG 1.4.11 holds to 3:1, not the 4.5:1 of text.
              final icon = isIconGlyph(text);
              final large = icon || isLarge(size, bold);
              final ratio = contrastRatio(pair.$1, pair.$2);
              if (ratio < (large ? minContrastLarge : minContrast)) {
                final shown = text.length > 40
                    ? '${text.substring(0, 40)}…'
                    : text;
                final problem =
                    'contrast ${ratio.toStringAsFixed(2)}:1 '
                    '(${_hex(pair.$2)} on ${_hex(pair.$1)}), needs '
                    '${large ? '3' : '4.5'}:1 for '
                    '${icon
                        ? 'an icon'
                        : large
                        ? 'large text'
                        : 'body text'} (${size.toStringAsFixed(0)} px'
                    '${bold ? ' bold' : ''}). '
                    '${_sourceOf(element) ?? ''}';
                final seen = issues[problem];
                issues[problem] = (seen?.$1 ?? '"$shown"', (seen?.$2 ?? 0) + 1);
              }
            }
          }
        }
      }
      element.visitOnstageChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitOnstageChildren(visit);
    return (
      issues: [
        for (final MapEntry(key: problem, value: (text, count))
            in issues.entries)
          '$text${count > 1 ? ' and ${count - 1} more like it' : ''} '
                  '$problem'
              .trim(),
      ],
      underBanner: underBanner,
    );
  }

  /// How far a `Banner` ribbon reaches from its corner along each edge, in
  /// logical pixels. The framework paints a 12 px band 40 px out along the
  /// diagonal; 64 px covers it with a little margin.
  static const double bannerReach = 64;

  /// The corner square each on-screen `Banner` paints its ribbon over, in
  /// global logical pixels. Check for paragraphs in the same walk so
  /// a text-free screen needs no readback unless a preview was requested.
  static (List<Rect>, bool) _contrastTargets() {
    var hasText = false;
    final corners = <Rect>[];
    void visit(Element element) {
      final widget = element.widget;
      if (isSecondaryView(widget)) return;
      if (!hasText &&
          element is RenderObjectElement &&
          element.renderObject is RenderParagraph) {
        hasText = true;
      }
      if (widget is Banner) {
        final ro = element.renderObject;
        if (ro is RenderBox && ro.attached && ro.hasSize) {
          final box = ro.localToGlobal(Offset.zero) & ro.size;
          final rtl =
              (widget.textDirection ??
                  element
                      .getInheritedWidgetOfExactType<Directionality>()
                      ?.textDirection) ==
              TextDirection.rtl;
          final location = widget.location;
          final start =
              location == BannerLocation.topStart ||
              location == BannerLocation.bottomStart;
          final left = start != rtl;
          final top =
              location == BannerLocation.topStart ||
              location == BannerLocation.topEnd;
          corners.add(
            Rect.fromLTWH(
              left ? box.left : box.right - bannerReach,
              top ? box.top : box.bottom - bannerReach,
              bannerReach,
              bannerReach,
            ),
          );
        }
      }
      element.visitOnstageChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitOnstageChildren(visit);
    return (corners, hasText);
  }

  static bool _isDisabledControl(Widget widget) {
    if (widget is Semantics) return widget.properties.enabled == false;
    if (widget is ButtonStyleButton) return !widget.enabled;
    if (widget is IconButton) return widget.onPressed == null;
    if (widget is TextField) return widget.enabled == false;
    // The same controls from the separate material_ui package are other
    // classes: `is` does not match them, their fields are the same.
    final type = typeNameOf(widget);
    try {
      final dynamic control = widget;
      if (type.endsWith('Button')) {
        return control.onPressed == null && control.onLongPress == null;
      }
      if (type == 'TextField') return control.enabled == false;
    } catch (_) {
      // Not a control with those fields.
    }
    return false;
  }

  static String? _sourceOf(Element element) {
    if (!SourceLocator.available) return null;
    final source = SourceLocator.nearestAppSource(element);
    return source == null ? null : 'Code: ${source.type} ${source.loc}.';
  }

  static String _hex(int argb) =>
      '#${(argb & 0xffffff).toRadixString(16).padLeft(6, '0')}';

  static Future<void> _settle() async {
    final hadOverlay = AiOverlayManager.clearNow();
    if (hadOverlay) {
      // Flush one frame so cleared AI ripple controllers dispose before
      // checking transientCallbackCount.
      await ScreenCapture.settle();
    }
    // Colors mid-animation are neither theme's (a theme switch fades for
    // 200 ms): let animations finish, but not a spinner that never does.
    if (SchedulerBinding.instance.transientCallbackCount > 0) {
      final deadline = DateTime.now().add(const Duration(seconds: 1));
      while (SchedulerBinding.instance.transientCallbackCount > 0 &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    }
    await ScreenCapture.settle();
    await Future<void>.delayed(Duration.zero);
  }

  /// One raster and one readback, shared by contrast and the preview.
  static Future<ScreenPixels> _screenPixels() async {
    final view = primaryView;
    if (view == null) throw StateError('No primary view to audit.');
    final ratio = captureRatio(view.physicalSize / view.devicePixelRatio);
    final image = await ScreenCapture.grab(pixelRatio: ratio);
    if (image == null) throw StateError('No rendered frame to audit.');
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        throw StateError('Could not read the screen for contrast.');
      }
      return ScreenPixels(
        Uint8List.sublistView(data),
        image.width,
        image.height,
        Offset.zero,
        ratio,
      );
    } finally {
      image.dispose();
    }
  }

  // At most 8 MiB of RGBA, including rounding up by OffsetLayer.toImage.
  static double captureRatio(Size size) => math.min(
    1.0,
    math.min(
      4096 / size.longestSide,
      math.sqrt(2000000 / (size.width * size.height)),
    ),
  );

  /// Background and foreground inside [rect], as 0xAARRGGBB; null if the
  /// box is one color or off screen. With [textColor] (the style's, when
  /// opaque) the foreground is that color and the background the most
  /// common color unlike it: bold or large text can cover most of its box.
  /// Without it, the most common color is the background and the one
  /// contrasting most with it the text.
  static (int, int)? dominantPair(
    ScreenPixels shot,
    Rect rect, {
    int? textColor,
  }) {
    final local = rect.shift(-shot.origin);
    final scale = shot.pixelRatio;
    final r =
        Rect.fromLTRB(
          local.left * scale,
          local.top * scale,
          local.right * scale,
          local.bottom * scale,
        ).intersect(
          Rect.fromLTWH(0, 0, shot.width.toDouble(), shot.height.toDouble()),
        );
    if (r.isEmpty || r.width < 2 || r.height < 2) return null;
    // At most ~4000 samples per text.
    final step = math.max(1, math.sqrt(r.width * r.height / 4000).floor());
    final counts = <int, int>{};
    for (var y = r.top.floor(); y < r.bottom.floor(); y += step) {
      for (var x = r.left.floor(); x < r.right.floor(); x += step) {
        final i = (y * shot.width + x) * 4;
        if (shot.rgba[i + 3] < 200) continue; // nothing opaque drawn here
        final c =
            0xff000000 |
            (shot.rgba[i] << 16) |
            (shot.rgba[i + 1] << 8) |
            shot.rgba[i + 2];
        counts[c] = (counts[c] ?? 0) + 1;
      }
    }
    if (textColor != null) {
      final textLum = _luminance(textColor);
      int? background;
      var bestCount = -1;
      for (final MapEntry(:key, :value) in counts.entries) {
        if (value <= bestCount) continue;
        final l = _luminance(key);
        final ratio = l >= textLum
            ? (l + 0.05) / (textLum + 0.05)
            : (textLum + 0.05) / (l + 0.05);
        if (ratio > 1.1) {
          bestCount = value;
          background = key;
        }
      }
      if (background == null) return null;
      return (background, 0xff000000 | textColor);
    }
    if (counts.length < 2) return null;
    var background = 0;
    var maxCount = -1;
    for (final MapEntry(:key, :value) in counts.entries) {
      if (value > maxCount) {
        maxCount = value;
        background = key;
      }
    }
    final bgLum = _luminance(background);
    var foreground = background;
    var best = 1.0;
    for (final c in counts.keys) {
      final l = _luminance(c);
      final ratio = l >= bgLum
          ? (l + 0.05) / (bgLum + 0.05)
          : (bgLum + 0.05) / (l + 0.05);
      if (ratio > best) {
        best = ratio;
        foreground = c;
      }
    }
    return foreground == background ? null : (background, foreground);
  }

  /// WCAG contrast ratio of two 0xAARRGGBB colors, 1–21.
  static double contrastRatio(int a, int b) {
    final la = _luminance(a);
    final lb = _luminance(b);
    return la >= lb ? (la + 0.05) / (lb + 0.05) : (lb + 0.05) / (la + 0.05);
  }

  static final Float64List _srgbLut = Float64List.fromList([
    for (var v = 0; v < 256; v++)
      v / 255 <= 0.04045
          ? (v / 255) / 12.92
          : math.pow(((v / 255) + 0.055) / 1.055, 2.4).toDouble(),
  ]);

  static double _luminance(int argb) =>
      0.2126 * _srgbLut[(argb >> 16) & 0xff] +
      0.7152 * _srgbLut[(argb >> 8) & 0xff] +
      0.0722 * _srgbLut[argb & 0xff];

  /// Places where the reading order moves clearly back up the screen: the
  /// next control ends above where the previous one starts.
  ///
  /// Moving up into the next column is how a multi-column layout is read
  /// (the left column to its end, then the top of the right one), so a
  /// control that lies wholly on the reading-forward side of the previous
  /// one is not a jump. [rtl] flips which side that is.
  static List<String> readingOrderJumps(
    List<(String, Rect)> order, {
    bool rtl = false,
    Rect? viewport,
  }) => [
    for (var i = 1; i < order.length; i++)
      if (order[i].$2.bottom < order[i - 1].$2.top - 4 &&
          // Content scrolled below the screen is read before a bar fixed
          // to the bottom of it: that is the order on screen once scrolled.
          !(viewport != null && order[i - 1].$2.top >= viewport.bottom) &&
          !_startsNextColumn(order[i - 1].$2, order[i].$2, rtl))
        'After ${order[i - 1].$1} (y ${order[i - 1].$2.top.round()}) a '
            'screen reader goes back up to ${order[i].$1} '
            '(y ${order[i].$2.top.round()}).',
  ];

  static Rect? _viewport() {
    final view = primaryView;
    if (view == null) return null;
    return Offset.zero & (view.physicalSize / view.devicePixelRatio);
  }

  static bool _startsNextColumn(Rect previous, Rect next, bool rtl) =>
      rtl ? next.right <= previous.left + 4 : next.left >= previous.right - 4;
}

/// A screenshot's RGBA bytes and where its top-left is on screen.
class ScreenPixels {
  ScreenPixels(
    this.rgba,
    this.width,
    this.height,
    this.origin, [
    this.pixelRatio = 1,
  ]);
  final double pixelRatio;
  final Uint8List rgba;
  final int width;
  final int height;
  final Offset origin;
}

class _Node {
  _Node(this.id, this.data, this.rect);
  final int id;
  final SemanticsData data;
  final Rect rect;

  SemanticsFlags get flags => data.flagsCollection;

  bool get rtl => data.textDirection == TextDirection.rtl;

  bool get actionable =>
      data.hasAction(SemanticsAction.tap) ||
      data.hasAction(SemanticsAction.longPress) ||
      flags.isTextField;

  bool get labeled =>
      '${data.label}${data.value}${data.hint}${data.tooltip}'.trim().isNotEmpty;

  String get role => flags.isTextField
      ? 'Text field'
      : flags.isButton
      ? 'Button'
      : flags.isLink
      ? 'Link'
      : 'Tappable';

  String get name {
    final label = data.label.isNotEmpty ? data.label : data.tooltip;
    final text = label.replaceAll('\n', ' ').trim();
    if (text.isEmpty) return '${role.toLowerCase()} (no label)';
    return '"${text.length > 30 ? '${text.substring(0, 30)}…' : text}"';
  }
}
