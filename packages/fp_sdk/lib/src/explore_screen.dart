import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'ai_overlay_manager.dart';
import 'app_crawler.dart';
import 'app_settings_override.dart';
import 'error_inspector.dart';
import 'hit_test_utils.dart';
import 'navigation_tracker.dart';
import 'onstage.dart';
import 'platform_channel_mocks.dart';
import 'scroll_jump.dart';
import 'source_locator.dart';
import 'state_history.dart';
import 'type_names.dart';
import 'widget_inspector.dart';

/// Only disposable flow shells opt in. A shell has no expression compiler
/// for resizeHeadless. Constrain the render tree as well as MediaQuery and
/// leave the engine's actual surface and device pixel ratio alone.
class ExploreScreen {
  static bool get enabled => FlutterPilotBinding.flowSize != null;

  static Size prepare(String size) {
    final parts = size.split('x');
    final target = Size(double.parse(parts.first), double.parse(parts.last));
    if (target.shortestSide <= 0 ||
        target.longestSide > 4096 ||
        !target.isFinite) {
      throw const FormatException('Invalid flow size.');
    }
    return FlutterPilotBinding.flowSize = target;
  }

  static Future<Map<String, dynamic>> resize(String size) async {
    final initial = FlutterPilotBinding.flowSize;
    final target = prepare(size);
    final binding = RendererBinding.instance;
    // The engine can report a frame while an async main is still opening
    // its database. Do not ask renderViews.single before runApp.
    final wait = Stopwatch()..start();
    while (binding.renderViews.isEmpty &&
        ErrorInspector.errors.isEmpty &&
        wait.elapsed.inSeconds < 5) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // prepare() ran before the first layout. FlutterPilotBinding already
    // applied these constraints and MediaQuery in wrapWithDefaultView.
    if (initial == target && binding.renderViews.singleOrNull?.size == target) {
      return {'windowSize': size};
    }
    if (binding.renderViews.isEmpty) {
      throw StateError('No render view after startup.');
    }
    (binding as FlutterPilotBinding).resizeFlow();
    await AppSettingsOverride.instance.setWindowSize(
      target.width,
      target.height,
    );
    if (binding.renderViews.single.size != target) {
      throw StateError('Viewport resize failed.');
    }
    return {'windowSize': size};
  }

  static Map<String, dynamic> inspect({required bool loading}) {
    final shape = <String>[];
    final labels = <String>{};
    final gestures = <Map<String, dynamic>>[];
    String? page, progress;
    var content = false;
    void visit(Element e, [bool skipText = false]) {
      final w = e.widget;
      if (w is AiOverlayMarker) return;
      final type = typeNameOf(w);
      // Don't turn input, transient feedback or control captions into
      // regression assertions. Collect only visible application copy.
      skipText =
          skipText ||
          type == 'SnackBar' ||
          type.endsWith('Button') ||
          type.endsWith('TextField') ||
          type == 'TextFormField' ||
          w is EditableText ||
          type == 'NavigationBar' ||
          HitTestUtils.isRouteBelowTop(w);
      if (debugIsWidgetLocalCreation(w)) {
        if (!skipText &&
            w is Text &&
            w.data != null &&
            w.data!.length <= 72 &&
            labels.length < 40 &&
            HitTestUtils.isElementVisible(e)) {
          labels.add(w.data!);
        }
        // An app's own drag handler can be absent from the tappable list.
        if (w is GestureDetector &&
            w.key is ValueKey<String> &&
            HitTestUtils.isElementHittable(e)) {
          final pan =
              w.onPanStart != null ||
              w.onPanUpdate != null ||
              w.onPanEnd != null;
          for (final direction in [
            if (pan ||
                w.onHorizontalDragStart != null ||
                w.onHorizontalDragUpdate != null ||
                w.onHorizontalDragEnd != null) ...[
              'left',
              'right',
            ],
            if (pan ||
                w.onVerticalDragStart != null ||
                w.onVerticalDragUpdate != null ||
                w.onVerticalDragEnd != null) ...[
              'up',
              'down',
            ],
          ]) {
            gestures.add({
              'key': (w.key as ValueKey<String>).value,
              'direction': direction,
            });
          }
        }
        final source = SourceLocator.locationOf(e);
        if (type == 'Scaffold' || type == 'CupertinoPageScaffold') {
          page = source;
        }
        if (shape.length < 160) shape.add('$type@$source');
      }
      if (type.endsWith('ProgressIndicator') ||
          type == 'CupertinoActivityIndicator') {
        progress = SourceLocator.nearestAppSource(e)?.loc;
      }
      if (w is RichText && w.text.toPlainText().trim().isNotEmpty ||
          w is RawImage ||
          w is EditableText ||
          w is Texture) {
        content = true;
      }
      e.visitOnstageChildren((child) => visit(child, skipText));
    }

    WidgetsBinding.instance.rootElement?.visitOnstageChildren(visit);
    final controls = PilotWidgetInspector.getInteractiveElements();
    final stack = NavigationTracker.stack;
    return {
      'route': stack.lastOrNull ?? NavigationTracker.unknown,
      'depth': stack.length,
      'shape': shape,
      'labels': labels
          .difference(
            controls.map((c) => c['text']).whereType<String>().toSet(),
          )
          .toList(),
      'gestures': gestures,
      'page': ?page,
      'progress': ?progress,
      'content': content,
      'loading': loading,
      'scroll': scrollableFor(null) != null,
      'changes': StateHistory.entries.length + StateHistory.dropped,
      'controls': [
        for (final c in controls)
          {...c, if (AppCrawler.isNavigation(c)) 'navigation': true},
      ],
      'errors': [
        for (final e in ErrorInspector.errors)
          {
            for (final k in ['exception', 'stackTrace', 'widget', 'library'])
              k: e[k],
          },
      ],
    };
  }
}
