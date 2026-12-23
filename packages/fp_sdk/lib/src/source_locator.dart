import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'ai_overlay_manager.dart';
import 'onstage.dart';
import 'widget_inspector.dart';

/// [root] as a pub root directory the widget inspector can match creation
/// locations against. Those are `file:` URI paths (`/D:/app/lib/x.dart`), so
/// a Windows path (`D:\app`) is turned into the path of its URI; anything
/// else is already in that form.
String pubRootFor(String root) => RegExp(r'^[A-Za-z]:[\\/]').hasMatch(root)
    ? Uri.file(root, windows: true).path
    : root;

/// "What code draws this?" (ROADMAP §5.1): the file:line in the app's own
/// code that creates a widget, and the app widgets above it.
///
/// Reads the creation locations that `--track-widget-creation` (on by
/// default for `flutter run` and `flutter test` in debug mode) records on
/// every widget, the same data DevTools' inspector shows.
class SourceLocator {
  /// Max app widgets listed above the source; the rest are counted.
  static const int maxAncestors = 8;

  /// Whether the app records creation locations (debug builds only).
  /// Profile builds can report tracking on, yet record no locations (and
  /// no `debugCreator`): only debug builds have them.
  static bool get available =>
      kDebugMode && WidgetInspectorService.instance.isWidgetCreationTracked();

  /// Where [element]'s widget is created, e.g. `lib/ui/tile.dart:42:7`.
  /// Null when the widget has no recorded location.
  ///
  /// Uses [InspectorSerializationDelegate.additionalNodeProperties] directly on
  /// `element.widget` (skipping `toDiagnosticsNode`, `debugDescribeChildren`,
  /// and `toDescription`) and caches per [Element] keyed on widget identity.
  static final _locCache = Expando<({Widget widget, String? location})>();
  static final _shortPathCache = <String, String>{};

  static String? locationOf(Element element) {
    final widget = element.widget;
    final cached = _locCache[element];
    if (cached != null && identical(cached.widget, widget)) {
      return cached.location;
    }
    final props = InspectorSerializationDelegate(
      service: WidgetInspectorService.instance,
      subtreeDepth: 0,
    ).additionalNodeProperties(DiagnosticsProperty<Object?>('', widget));
    final location = props['creationLocation'];
    String? formatted;
    if (location is Map) {
      final file = location['file']?.toString();
      if (file != null) {
        formatted =
            '${shortPath(file)}:${location['line']}:${location['column']}';
      }
    }
    _locCache[element] = (widget: widget, location: formatted);
    return formatted;
  }

  /// Of [files] (paths ending in what [shortPath] gives), those no widget on
  /// screen comes from: their code has not run on this screen.
  static List<String> notOnScreen(Iterable<String> files) {
    final missing = files.toSet();
    void visit(Element element) {
      if (missing.isEmpty) return;
      if (debugIsWidgetLocalCreation(element.widget)) {
        final at = locationOf(element);
        if (at != null) {
          final file = at.replaceFirst(RegExp(r':\d+:\d+$'), '');
          missing.removeWhere((f) => f == file || file.endsWith('/$f'));
        }
      }
      element.visitOnstageChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitOnstageChildren(visit);
    return missing.toList();
  }

  /// Nearest app-created widget at or above [element] and its location,
  /// without walking ancestors beyond the first match or computing bounds.
  static ({String type, String? loc})? nearestAppSource(Element element) {
    Element? found;
    if (debugIsWidgetLocalCreation(element.widget)) {
      found = element;
    } else {
      element.visitAncestorElements((a) {
        if (debugIsWidgetLocalCreation(a.widget)) {
          found = a;
          return false;
        }
        return true;
      });
    }
    if (found == null) return null;
    return (
      type: found!.widget.runtimeType.toString(),
      loc: locationOf(found!),
    );
  }

  /// `file:///Users/me/app/lib/ui/tile.dart` -> `lib/ui/tile.dart`.
  static String shortPath(String file) {
    final cached = _shortPathCache[file];
    if (cached != null) return cached;
    final path = file.startsWith('file://') ? Uri.parse(file).path : file;
    final lib = path.lastIndexOf('/lib/');
    final result = lib >= 0 ? path.substring(lib + 1) : path;
    if (_shortPathCache.length >= 4096) _shortPathCache.clear();
    _shortPathCache[file] = result;
    return result;
  }

  /// The element drawn at global logical point [position]: the deepest
  /// render object a tap there would hit, as the element that created it.
  /// Null when nothing but the app's root is there.
  static Element? elementAt(Offset position) {
    final binding = WidgetsBinding.instance;
    final viewId = binding.platformDispatcher.implicitView?.viewId;
    if (viewId == null) return null;
    final result = HitTestResult();
    binding.hitTestInView(result, position, viewId);
    Map<RenderObject, Element>? owners;
    for (final entry in result.path) {
      final target = entry.target;
      if (target is! RenderObject || target is RenderView) continue;
      final creator = target.debugCreator;
      // Profile builds set no debugCreator: find the owner in the tree.
      final element = creator is DebugCreator
          ? creator.element
          : (owners ??= _renderObjectOwners())[target];
      if (element == null || _inOverlay(element)) continue;
      return element;
    }
    return null;
  }

  static Map<RenderObject, Element> _renderObjectOwners() {
    final owners = <RenderObject, Element>{};
    void visit(Element e) {
      if (e is RenderObjectElement) owners[e.renderObject] = e;
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return owners;
  }

  static bool _inOverlay(Element element) {
    if (element.widget is AiOverlayMarker) return true;
    var inside = false;
    element.visitAncestorElements((a) {
      inside = a.widget is AiOverlayMarker;
      return !inside;
    });
    return inside;
  }

  /// The source of [element]: the nearest widget at or above it that the
  /// app's own code creates, its location, and the app widgets above that.
  static Map<String, dynamic> describe(Element element) {
    final widget = element.widget;
    final result = <String, dynamic>{
      'widget': {
        'type': widget.runtimeType.toString(),
        'key': ?PilotWidgetInspector.extractCleanKey(
          widget.key is GlobalKey ? null : widget.key,
        ),
        if (widget is Text)
          'text': widget.data ?? widget.textSpan?.toPlainText() ?? '',
        'bounds': ?_bounds(element),
      },
    };

    // The matched widget itself, then its ancestors: the first app-created
    // one is the source; the next ones are the chain an agent walks up.
    final chain = <Element>[if (debugIsWidgetLocalCreation(widget)) element];
    var total = chain.length;
    element.visitAncestorElements((a) {
      if (debugIsWidgetLocalCreation(a.widget)) {
        total++;
        if (chain.length <= maxAncestors) chain.add(a);
      }
      return true;
    });
    if (chain.isEmpty) return result;

    final source = chain.first;
    result['source'] = {
      'type': source.widget.runtimeType.toString(),
      'loc': ?locationOf(source),
      if (!identical(source, element))
        'note':
            '${widget.runtimeType} is created inside '
            '${source.widget.runtimeType} (framework or package code); '
            'this is the app code that draws it.',
    };
    final ancestors = [
      for (final a in chain.skip(1))
        '${a.widget.runtimeType} ${locationOf(a) ?? ''}'.trim(),
    ];
    if (ancestors.isNotEmpty) result['ancestors'] = ancestors;
    if (total > chain.length) {
      result['moreAncestors'] = total - chain.length;
    }
    return result;
  }

  static Map<String, int>? _bounds(Element element) {
    final ro = element.renderObject;
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
    final pos = ro.localToGlobal(Offset.zero);
    return {
      'x': pos.dx.round(),
      'y': pos.dy.round(),
      'w': ro.size.width.round(),
      'h': ro.size.height.round(),
    };
  }
}
