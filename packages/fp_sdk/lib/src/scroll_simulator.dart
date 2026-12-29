import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'hit_test_utils.dart';
import 'widget_inspector.dart';
import 'onstage.dart';

/// Brings a widget on screen by scrolling the lists around it, including
/// lazy lists (ListView.builder, grids, slivers) where it isn't built yet.
///
/// Scrolls through each list's [ScrollPosition] a page at a time, not with
/// drag gestures: a drag depends on the app's ScrollBehavior and flings past
/// the target. A jump still sends scroll notifications, so "load more"
/// listeners run as for a user.
class ScrollSimulator {
  /// How long a search may take before giving up.
  ScrollSimulator({this.timeLimit = const Duration(milliseconds: 2800)});

  final Duration timeLimit;

  /// A PageView can change screens. Only page it on an explicit request.
  static Future<bool> scrollUntilVisible(String target, {bool pages = false}) =>
      ScrollSimulator().search(target, pages: pages);

  final _clock = Stopwatch();
  final _yield = Stopwatch();
  final _searched = <ScrollableState>{};
  final _starts = <ScrollableState, double>{};
  bool incomplete = false;
  bool _coveredRoute = false;
  bool get allowPartial => !incomplete && !_coveredRoute && blocked == null;
  String? blocked;

  String get report {
    final offsets = <String>[];
    var restored = true;
    var detached = false;
    for (final entry in _starts.entries) {
      if (!entry.key.mounted) {
        detached = true;
        continue;
      }
      final p = entry.key.position;
      if (!p.hasPixels) continue;
      if ((p.pixels - entry.value).abs() > 0.1) restored = false;
      if (offsets.length < 3) {
        offsets.add('${p.axis.name} ${p.pixels.toStringAsFixed(1)}');
      }
    }
    return [
      if (_coveredRoute)
        'Another route is on top. Lists behind it were skipped.',
      if (incomplete)
        'Search stopped at the time limit. Some rows may be unexamined.',
      if (detached) 'A list left the tree. Its current offset is unknown.',
      if (offsets.isNotEmpty)
        'Scroll offset${restored ? " restored" : ""}: ${offsets.join(", ")}.',
    ].join(' ');
  }

  Future<bool> search(String target, {bool pages = false}) async {
    _clock.start();
    _yield.start();
    var found = false;
    final handles = <KeepAliveHandle>[];
    try {
      final built = PilotWidgetInspector.findElement(target, partial: false);
      if (built != null) {
        found = await _reveal(built, target);
        return found;
      }
      for (final list in _lists(
        WidgetsBinding.instance.rootElement,
        pages: pages,
      )) {
        if (!list.mounted) continue;
        // Moving the outer list can dispose a visible carousel and lose
        // its offset. Keep the original rows alive until we put them back.
        for (final inner in _lists(list.context as Element, pages: pages)) {
          if (inner.position.pixels == inner.position.minScrollExtent) continue;
          final handle = KeepAliveHandle();
          handles.add(handle);
          KeepAliveNotification(handle).dispatch(inner.context);
        }
        found = await _search(list, target, pages);
        if (found || incomplete || blocked != null) break;
      }
      return found;
    } finally {
      try {
        if (!found) {
          for (final entry in _starts.entries.toList().reversed) {
            await _jump(entry.key, entry.value);
          }
        }
      } finally {
        for (final handle in handles) {
          handle.dispose();
        }
      }
    }
  }

  Future<bool> _reveal(Element element, String target) async {
    if (PilotWidgetInspector.lastMatchHittable) return true;
    blocked = HitTestUtils.pointerBlock(element);
    if (blocked != null) return false;
    element.visitAncestorElements((e) {
      if (e is StatefulElement && e.state is ScrollableState) {
        final state = e.state as ScrollableState;
        _starts.putIfAbsent(state, () => state.position.pixels);
      }
      return true;
    });
    try {
      await Scrollable.ensureVisible(element, alignment: 0.5);
    } catch (_) {
      return false;
    }
    await _frame();
    final shown = PilotWidgetInspector.findElement(target, partial: false);
    if (shown == null) return false;
    if (PilotWidgetInspector.lastMatchHittable) return true;
    blocked = HitTestUtils.missedHit(shown);
    return false;
  }

  // "Row 3" in a list opened at row 400, or "add480" at the top.
  // The number is only a hint for the first page to check. An id need not
  // be an index and sliver extents are estimates. Always verify the exact
  // target, then sweep normally if this guess missed.
  static double? _firstPage(ScrollableState list, String target) {
    final match = RegExp(r'^\D+(\d+)$').firstMatch(target);
    final index = int.tryParse(match?[1] ?? '');
    final p = list.position;
    if (index == null ||
        !p.maxScrollExtent.isFinite ||
        !p.minScrollExtent.isFinite) {
      return null;
    }
    double? page;
    void visit(Element e) {
      if (page != null || e.widget is Scrollable) return;
      if (e is SliverMultiBoxAdaptorElement) {
        final count = e.estimatedChildCount;
        if (count != null && index < count) {
          final extent =
              p.maxScrollExtent - p.minScrollExtent + p.viewportDimension;
          page =
              (p.minScrollExtent +
                      (index + 0.5) * extent / count -
                      p.viewportDimension / 2)
                  .clamp(p.minScrollExtent, p.maxScrollExtent);
        }
        return;
      }
      e.visitOnstageChildren(visit);
    }

    list.context.visitChildElements(visit);
    return page;
  }

  // A variable-extent SliverList lays out intervening rows on a jump.
  // Alternating ends rebuilds them quadratically. Sweep in one direction
  // from the nearer end, using the current extent as estimates change.
  Future<bool> _search(ScrollableState list, String target, bool pages) async {
    if (!list.mounted || !_searched.add(list)) return false;
    final p = list.position;
    final start = p.pixels;
    final whole = _holdsAllItsContent(list);
    var guess = whole ? null : _firstPage(list, target);
    final from = guess ?? start;
    final backwards =
        !whole && p.maxScrollExtent - from < from - p.minScrollExtent;
    final end = whole || backwards ? p.maxScrollExtent : p.minScrollExtent;
    var offset = guess ?? (end.isFinite ? end : start);
    while (list.mounted) {
      if (_clock.elapsed >= timeLimit) {
        incomplete = true;
        break;
      }
      if (p.pixels != offset) {
        await _jump(list, offset);
        if (!list.mounted) break;
        final element = PilotWidgetInspector.findElement(
          target,
          under: list.context as Element,
          partial: false,
        );
        if (element != null) {
          if (await _reveal(element, target)) return true;
          if (blocked != null) break;
        }
      }
      if (!list.mounted) break;
      if (guess != null && guess != end) {
        guess = null;
        offset = end;
        continue;
      }
      for (final inner in _lists(list.context as Element, pages: pages)) {
        if (await _search(inner, target, pages)) return true;
        if (incomplete || blocked != null) break;
      }
      if (incomplete || blocked != null || !list.mounted || whole) break;
      final step = p.viewportDimension * 0.9;
      if (step < 1) break;
      final next = (offset + (backwards ? -step : step)).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if (next == offset) break;
      offset = next;
    }
    await _jump(list, start);
    return false;
  }

  /// Whether [list] built its whole content: a [SingleChildScrollView] or the
  /// inside of a text field, not a list that builds what it shows.
  static bool _holdsAllItsContent(ScrollableState list) {
    var all = false;
    list.context.visitAncestorElements((e) {
      all = e.widget is SingleChildScrollView || e.widget is EditableText;
      return !all && e.widget is! Scrollable;
    });
    return all;
  }

  Future<void> _jump(ScrollableState list, double pixels) async {
    if (!list.mounted) return;
    final p = list.position;
    final offset = pixels.clamp(p.minScrollExtent, p.maxScrollExtent);
    if (p.pixels == offset) return;
    _starts.putIfAbsent(list, () => p.pixels);
    p.jumpTo(offset);
    await _frame();
  }

  /// The outermost scrollable lists on screen below [root] (not [root]
  /// itself) that have something to scroll.
  ///
  /// Without [pages], what the current page of a [PageView] holds instead
  /// of the page view.
  List<ScrollableState> _lists(Element? root, {bool pages = true}) {
    final found = <ScrollableState>[];
    void visit(Element element) {
      if (HitTestUtils.isRouteBelowTop(element.widget)) {
        _coveredRoute = true;
        return;
      }
      if (element is StatefulElement && element.state is ScrollableState) {
        final state = element.state as ScrollableState;
        final p = state.position;
        final fullPages = switch (p as ScrollMetrics) {
          PageMetrics(:final viewportFraction) => viewportFraction >= 1,
          _ => false,
        };
        if (pages || !fullPages) {
          if (p.hasContentDimensions && p.maxScrollExtent > p.minScrollExtent) {
            found.add(state);
            return;
          }
        }
      }
      element.visitOnstageChildren(visit);
    }

    root?.visitOnstageChildren(visit);
    return found;
  }

  // Process intermediate pages without waiting for vsync each time.
  // Yield periodically for input, scroll listeners and animations.
  Future<void> _frame() async {
    final binding = WidgetsBinding.instance;
    final root = binding.rootElement;
    if ((!binding.framesEnabled || _yield.elapsedMilliseconds < 80) &&
        binding.schedulerPhase == SchedulerPhase.idle &&
        root != null) {
      binding.buildOwner!.buildScope(root);
      // Drain dirty layers before disposing rows. Otherwise the next
      // frame tries to paint a layer that finalizeTree already released.
      binding.rootPipelineOwner
        ..flushLayout()
        ..flushCompositingBits()
        ..flushPaint();
      // As a frame ends: unmount what scrolled out. Left inactive, a row's
      // list still reports mounted, and scrolling it fails.
      binding.buildOwner!.finalizeTree();
      return;
    }
    _yield.reset();
    final done = Completer<void>();
    binding.addPostFrameCallback((_) {
      if (!done.isCompleted) done.complete();
    });
    binding.scheduleForcedFrame();
    await done.future.timeout(
      const Duration(milliseconds: 200),
      onTimeout: () {},
    );
  }
}
