import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'ai_overlay_manager.dart';
import 'app_crawler.dart';
import 'app_settings_override.dart';
import 'error_inspector.dart';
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
    final target = prepare(size);
    final binding = RendererBinding.instance;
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
    String? page, progress;
    var content = false;
    void visit(Element e) {
      final w = e.widget;
      if (w is AiOverlayMarker) return;
      final type = typeNameOf(w);
      if (debugIsWidgetLocalCreation(w)) {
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
      e.visitOnstageChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitOnstageChildren(visit);
    final controls = PilotWidgetInspector.getInteractiveElements();
    final stack = NavigationTracker.stack;
    return {
      'route': stack.lastOrNull ?? NavigationTracker.unknown,
      'depth': stack.length,
      'shape': shape,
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
