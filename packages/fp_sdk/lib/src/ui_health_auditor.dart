import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart' show Theme, ThemeData;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'design_token_auditor.dart';
import 'error_inspector.dart';
import 'hit_test_utils.dart';
import 'navigation_tracker.dart';
import 'source_locator.dart';
import 'text_sizes.dart';
import 'type_names.dart';
import 'widget_inspector.dart';
import 'onstage.dart';

/// Audits the visible screen for layout defects and undersized tap targets.
///
/// A `RenderFlex` overflow is only the loudest failure. The quiet ones an
/// operator hits first are a scrollable that has no room left to show its
/// content (a landscape phone whose search bar and filter chips fill the
/// window) and a label that is silently cut with an ellipsis. Neither throws,
/// so neither used to appear here.
class UiHealthAuditor {
  /// A vertical scrollable this short cannot show a list row plus a hint; the
  /// screen reads as "empty" even though the list has content.
  static const double minUsableViewport = 120;

  /// Material's 48dp on touch platforms; WCAG 2.5.8's 24px on desktop/web,
  /// where Flutter deliberately uses denser controls.
  static double get minTouchTargetSize {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return kIsWeb ? 24 : 48;
      default:
        return 24;
    }
  }

  static bool _isFlexOverflowing(RenderFlex ro) {
    if (!ro.hasSize || ro.firstChild == null) return false;
    // When clipping is enabled, Flutter's RenderFlex returns a non-null clip
    // rect iff `_hasOverflow` is true — an O(1) check with zero allocations.
    if (ro.clipBehavior != Clip.none) {
      return ro.describeApproximatePaintClip(ro) != null;
    }
    // For Clip.none, pre-check numerically whether children exceed mainSize
    // before falling back to toStringShort().
    final isVertical = ro.direction == Axis.vertical;
    final mainSize = isVertical ? ro.size.height : ro.size.width;
    var total = 0.0;
    var count = 0;
    RenderBox? child = ro.firstChild;
    while (child != null) {
      count++;
      if (child.hasSize) {
        total += isVertical ? child.size.height : child.size.width;
      }
      child = (child.parentData as FlexParentData?)?.nextSibling;
    }
    if (count > 1) total += ro.spacing * (count - 1);
    if (total <= mainSize + precisionErrorTolerance) return false;
    return ro.toStringShort().contains('OVERFLOWING');
  }

  static bool _isIndeterminateProgress(Widget widget) {
    final type = typeNameOf(widget);
    if (type == 'CupertinoActivityIndicator' ||
        type == 'RefreshProgressIndicator') {
      return true;
    }
    if (!type.endsWith('ProgressIndicator')) return false;
    try {
      return (widget as dynamic).value == null;
    } catch (_) {
      return true;
    }
  }

  /// Lightweight post-action check: scans only flex overflows, clipped
  /// controls, and whether an indeterminate progress indicator is showing, in
  /// one single pass without cramped/clippedText/accessibility/route overhead.
  static ({
    List<Map<String, dynamic>> overflows,
    List<Map<String, dynamic>> clippedElements,
    bool loading,
  })
  postActionHealth({required List<Map<String, dynamic>> interactiveElements}) {
    final root = WidgetsBinding.instance.rootElement;
    final overflows = <Map<String, dynamic>>[];
    final seenFlexes = <RenderFlex>{};
    var loading = false;

    void visit(Element element) {
      final widget = element.widget;
      if (HitTestUtils.isRouteBelowTop(widget)) return;
      if (!loading && _isIndeterminateProgress(widget)) {
        loading = true;
      }
      final ro = element.renderObject;
      if (widget is Flex &&
          ro is RenderFlex &&
          ro.attached &&
          seenFlexes.add(ro) &&
          _isFlexOverflowing(ro)) {
        final pos = ro.localToGlobal(Offset.zero);
        final flexOverflow = _computeFlexOverflow(ro);
        final px = flexOverflow['pixels'];
        final side = flexOverflow['side'];
        final src = _source(element);
        final pxStr = px != null ? 'by ${px}px on the $side' : 'on the $side';
        overflows.add({
          'type': typeNameOf(widget),
          'pixels': ?px,
          'side': side,
          'axis': flexOverflow['axis'],
          'details':
              'overflowed $pxStr at (${pos.dx.round()}, ${pos.dy.round()}), '
              'size: ${ro.size.width.round()}x${ro.size.height.round()}',
          'source': src,
        });
      }
      element.visitOnstageChildren(visit);
    }

    if (root != null) visit(root);
    return (
      overflows: overflows,
      clippedElements: detectClippedElements(
        interactiveElements: interactiveElements,
      ),
      loading: loading,
    );
  }

  /// A caller building a snapshot can share its controls with both checks.
  /// The list must come from this frame, before yielding to the event loop.
  /// [summary] skips the extra overlap walk and type details that neither
  /// getAppSnapshot nor the crawler returns.
  static Map<String, dynamic> audit({
    bool summary = false,
    bool designQuality = false,
    bool conventions = false,
    Map<String, dynamic> designSpec = const {},
    List<Map<String, dynamic>>? interactiveElements,
  }) {
    final root = WidgetsBinding.instance.rootElement;
    final overflows = <Map<String, dynamic>>[];
    final cramped = <Map<String, dynamic>>[];
    final clipped = <Map<String, dynamic>>[];
    final design = designQuality
        ? DesignTokenAuditor(spec: designSpec, includeSamples: conventions)
        : null;
    final seenFlexes = <RenderFlex>{};
    final seenViewports = <RenderViewportBase>{};
    final seenParagraphs = <RenderParagraph>{};
    final fixedText = <Map<String, dynamic>>[];
    final textSizes = TextSizes();
    // The innermost of the first chain of boxes without a size: layout goes
    // down it to the one that failed, and never reaches what comes after.
    Element? unlaid;
    var unlaidFound = false;

    void visit(Element element, ThemeData? theme) {
      final widget = element.widget;
      if (HitTestUtils.isRouteBelowTop(widget)) return;
      final currentTheme = design != null && widget is Theme
          ? widget.data
          : theme;
      final ro = element.renderObject;
      // Row, DefaultTextStyle, etc. can share one RenderFlex; report it once,
      // named after the Flex widget that owns it.
      if (widget is Flex &&
          ro is RenderFlex &&
          ro.attached &&
          seenFlexes.add(ro) &&
          _isFlexOverflowing(ro)) {
        final pos = ro.localToGlobal(Offset.zero);
        final flexOverflow = _computeFlexOverflow(ro);
        final px = flexOverflow['pixels'];
        final side = flexOverflow['side'];
        final src = _source(element);
        final pxStr = px != null ? 'by ${px}px on the $side' : 'on the $side';
        overflows.add({
          'type': typeNameOf(widget),
          'pixels': ?px,
          'side': side,
          'axis': flexOverflow['axis'],
          'details':
              'overflowed $pxStr at (${pos.dx.round()}, ${pos.dy.round()}), '
              'size: ${ro.size.width.round()}x${ro.size.height.round()}',
          'source': src,
        });
      }
      // A vertical list that can scroll but shows less than a row: the screen
      // has content the operator cannot see, and nothing throws.
      if (ro is RenderViewportBase &&
          ro.attached &&
          ro.axis == Axis.vertical &&
          seenViewports.add(ro)) {
        final offset = ro.offset;
        if (offset is ScrollPosition &&
            offset.hasContentDimensions &&
            // Content at least twice the viewport: a list that only scrolls a
            // few dp past a 100 dp viewport is short, not starved.
            offset.maxScrollExtent > ro.size.height &&
            ro.size.height < minUsableViewport) {
          final pos = ro.localToGlobal(Offset.zero);
          cramped.add({
            'type': typeNameOf(widget),
            'details':
                'at (${pos.dx.round()}, ${pos.dy.round()}): shows '
                '${ro.size.height.round()} dp of '
                '${(ro.size.height + offset.maxScrollExtent).round()} dp '
                'of content, so the list has almost no room',
            'source': _source(element),
          });
        }
      }
      if (!unlaidFound &&
          ro is RenderBox &&
          ro.attached &&
          !ro.hasSize &&
          debugIsWidgetLocalCreation(widget)) {
        unlaid = element;
      }
      if (!summary && widget is Text && ro is RenderParagraph) {
        textSizes.observe(element, ro);
      }
      if (!summary &&
          widget is Text &&
          ro is RenderParagraph &&
          fixedText.length < 20 &&
          _ignoresTextScale(element, ro)) {
        final text = ro.text.toPlainText().trim();
        if (text.isNotEmpty) {
          fixedText.add({
            'text': text.length > 40 ? '${text.substring(0, 40)}…' : text,
            'source': _source(element),
          });
        }
      }
      // Text the layout cut (an ellipsis or a clip) although the widget's own
      // parent had room to lay it out differently.
      if (ro is RenderParagraph &&
          isLaidOut(ro) &&
          seenParagraphs.add(ro) &&
          ro.didExceedMaxLines) {
        final text = ro.text.toPlainText().trim();
        if (text.length > 3) {
          final pos = ro.localToGlobal(Offset.zero);
          clipped.add({
            'text': text.length > 80 ? '${text.substring(0, 80)}…' : text,
            'details':
                'at (${pos.dx.round()}, ${pos.dy.round()}), '
                '${ro.size.width.round()}x${ro.size.height.round()}',
            'source': _source(element),
          });
        }
      }
      design?.observe(element, theme: currentTheme);
      element.visitOnstageChildren((c) => visit(c, currentTheme));
      if (identical(element, unlaid)) unlaidFound = true;
    }

    if (root != null) visit(root, null);

    final min = minTouchTargetSize;
    final controls =
        interactiveElements ?? PilotWidgetInspector.getInteractiveElements();
    final accessibilityIssues = [
      for (final e in controls)
        if ((e['bounds']['width'] as int) < min ||
            (e['bounds']['height'] as int) < min)
          {
            'target': e['key'] ?? e['text'] ?? e['type'],
            'type': e['type'],
            'issue':
                'Tap target ${e['bounds']['width']}x${e['bounds']['height']} '
                'is smaller than ${min.round()}x${min.round()}.',
            if (e['source'] != null) 'source': e['source'],
          },
    ];

    final clippedElements = detectClippedElements(
      interactiveElements: controls,
    );

    // Deliberately not part of isHealthy: an ellipsized identifier (a UUID in
    // a table cell) is sometimes the right answer, so clippedText is a list to
    // read, not a pass/fail gate. Clipped interactive elements, however, are
    // severe usability defects that compromise screen interaction.
    final result = <String, dynamic>{
      'isHealthy':
          unlaid == null &&
          overflows.isEmpty &&
          cramped.isEmpty &&
          accessibilityIssues.isEmpty &&
          clippedElements.isEmpty,
      'route': NavigationTracker.currentRoute,
      'window': _window(),
      'overflowCount': overflows.length,
      'accessibilityIssueCount': accessibilityIssues.length,
      'crampedScrollableViewCount': cramped.length,
      'clippedTextCount': clipped.length,
      'clippedElementCount': clippedElements.length,
      'overflows': overflows,
      'accessibilityIssues': accessibilityIssues,
      'crampedScrollables': cramped,
      'clippedText': clipped,
      'clippedElements': clippedElements,
      'layoutFailed': [
        if (unlaid case final e?)
          {'type': typeNameOf(e.widget), 'source': _source(e)},
      ],
      if (!summary) ...{
        'coveredControls': PilotWidgetInspector.coveredControls(),
        'fixedText': fixedText,
        'textSizes': textSizes.findings(_source),
      },
    };
    if (design != null) result.addAll(design.result());
    return result;
  }

  /// Text laid out at its own size while the user has asked for larger text.
  /// Only known while the text scale is raised.
  static bool _ignoresTextScale(Element element, RenderParagraph paragraph) {
    if (paragraph.textScaler.scale(20) > 20.5) return false;
    final wanted = element
        .getInheritedWidgetOfExactType<MediaQuery>()
        ?.data
        .textScaler
        .scale(20);
    return wanted != null && wanted > 21;
  }

  /// Detects interactive elements that are partially cut off by screen boundaries.
  static List<Map<String, dynamic>> detectClippedElements({
    List<Map<String, dynamic>>? interactiveElements,
  }) {
    final view =
        WidgetsBinding.instance.platformDispatcher.implicitView ??
        WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    if (view == null) return const [];
    final dpr = view.devicePixelRatio > 0 ? view.devicePixelRatio : 1.0;
    final logicalWidth = view.physicalSize.width / dpr;
    final logicalHeight = view.physicalSize.height / dpr;
    if (logicalWidth <= 0 || logicalHeight <= 0) return const [];

    final clipped = <Map<String, dynamic>>[];
    for (final e
        in interactiveElements ??
            PilotWidgetInspector.getInteractiveElements()) {
      final bounds = e['bounds'] as Map<String, dynamic>?;
      if (bounds == null) continue;
      final x = (bounds['x'] as num?)?.toDouble() ?? 0.0;
      final y = (bounds['y'] as num?)?.toDouble() ?? 0.0;
      final w = (bounds['width'] as num?)?.toDouble() ?? 0.0;
      final h = (bounds['height'] as num?)?.toDouble() ?? 0.0;

      // A row cut off where its list scrolls is how lists look, not a bug:
      // scrolling brings it into view.
      if (e['scrollClipped'] == true) continue;

      // Detect partially cut-off interactive controls on screen edges.
      //
      // Report only an overshoot that reaches a whole pixel. A widget whose edge
      // lands exactly on the viewport reports bounds equal to it to within
      // layout rounding — e.g. a bottom navigation bar at y 640 + h 68 on a
      // 708dp screen — and comparing with a strict `>` flagged that as
      // "cut off by 0px", which buried real findings in noise on every route
      // audited. `round()` gives the same guard for free: an overshoot below
      // 0.5px rounds to 0 and is not reported.
      final verticalOverlap = y < logicalHeight && y + h > 0;
      final horizontalOverlap = x < logicalWidth && x + w > 0;
      final bottomPx = (y + h - logicalHeight).round();
      final rightPx = (x + w - logicalWidth).round();
      final topPx = (-y).round();
      final leftPx = (-x).round();

      if (verticalOverlap && bottomPx > 0) {
        clipped.add(_clippedReport(e, bounds, 'bottom', bottomPx));
      } else if (horizontalOverlap && rightPx > 0) {
        clipped.add(_clippedReport(e, bounds, 'right', rightPx));
      } else if (verticalOverlap && topPx > 0) {
        clipped.add(_clippedReport(e, bounds, 'top', topPx));
      } else if (horizontalOverlap && leftPx > 0) {
        clipped.add(_clippedReport(e, bounds, 'left', leftPx));
      }
    }
    return clipped;
  }

  static Map<String, dynamic> _clippedReport(
    Map<String, dynamic> e,
    Map<String, dynamic> bounds,
    String side,
    int cutPx,
  ) => {
    'target': e['key'] ?? e['text'] ?? e['type'],
    'type': e['type'],
    'issue': 'partially clipped by viewport $side edge (cut off by ${cutPx}px)',
    'bounds': bounds,
    if (e['source'] != null) 'source': e['source'],
  };

  /// Calculates the overflow amount and overflowing edge of a [RenderFlex].
  static Map<String, dynamic> _computeFlexOverflow(RenderFlex ro) {
    try {
      final isVertical = ro.direction == Axis.vertical;
      double maxChildEnd = 0.0;
      double maxCrossEnd = 0.0;
      RenderBox? child = ro.firstChild;
      while (child != null) {
        if (child.hasSize) {
          final parentData = child.parentData;
          if (parentData is BoxParentData) {
            final end = isVertical
                ? parentData.offset.dy + child.size.height
                : parentData.offset.dx + child.size.width;
            if (end > maxChildEnd) maxChildEnd = end;

            final crossEnd = isVertical
                ? parentData.offset.dx + child.size.width
                : parentData.offset.dy + child.size.height;
            if (crossEnd > maxCrossEnd) maxCrossEnd = crossEnd;
          }
        }
        child = (child.parentData as FlexParentData?)?.nextSibling;
      }
      final mainSize = isVertical ? ro.size.height : ro.size.width;
      final crossSize = isVertical ? ro.size.width : ro.size.height;

      double overflowPixels = 0.0;
      String side = isVertical ? 'bottom' : 'right';
      if (maxChildEnd > mainSize) {
        overflowPixels = maxChildEnd - mainSize;
      } else if (maxCrossEnd > crossSize) {
        overflowPixels = maxCrossEnd - crossSize;
        side = isVertical ? 'right' : 'bottom';
      }

      // Also check ErrorInspector for an exact match from the Flutter error report
      if (overflowPixels <= 0.0) {
        for (final err in ErrorInspector.errors.reversed) {
          final diag = err['overflowDiagnosis'] as Map<String, dynamic>?;
          if (diag != null && diag['overflowPixels'] != null) {
            overflowPixels = (diag['overflowPixels'] as num).toDouble();
            side = diag['side']?.toString() ?? side;
            break;
          }
        }
      }

      final roundedPixels = (overflowPixels * 10).round() / 10;
      return {
        'pixels': roundedPixels > 0 ? roundedPixels : null,
        'side': side,
        'axis': isVertical ? 'vertical' : 'horizontal',
      };
    } catch (_) {
      return {'pixels': null, 'side': 'edge', 'axis': 'unknown'};
    }
  }

  /// The window the findings belong to: a landscape phone at 1.3x and a
  /// desktop window produce different reports for the same route.
  static String _window() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return 'unknown';
    final size = view.physicalSize / view.devicePixelRatio;
    final scale = view.platformDispatcher.textScaleFactor;
    return '${size.width.round()}x${size.height.round()} @${scale.toStringAsFixed(2)}x';
  }

  static String? _source(Element element) {
    try {
      final direct = SourceLocator.locationOf(element);
      if (direct != null && !direct.contains('package:flutter/')) {
        return direct;
      }
      String? appLoc;
      element.visitAncestorElements((a) {
        if (debugIsWidgetLocalCreation(a.widget)) {
          final loc = SourceLocator.locationOf(a);
          if (loc != null) {
            appLoc = '$loc (${a.widget.runtimeType})';
            return false;
          }
        }
        return true;
      });
      return appLoc ?? direct;
    } catch (_) {
      return null;
    }
  }
}
