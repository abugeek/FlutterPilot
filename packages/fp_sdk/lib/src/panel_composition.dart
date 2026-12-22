part of 'composition_auditor.dart';

// Compare repeated layout boxes. Their bounds include margins and need not
// be the exact painted outline. Never read labels or build offscreen rows.
class _Panel {
  _Panel(this.element, this.surface);
  final Element element;
  final bool surface;
  Element? inside;
  late final Rect? bounds = _bounds(element);
}

bool _surface(Widget w) {
  if (w is Card || baseTypeNameOf(w) == 'Card') return true;
  final decoration = switch (w) {
    Container c => c.decoration,
    DecoratedBox d when d.position == DecorationPosition.background =>
      d.decoration,
    _ => null,
  };
  if (decoration is! BoxDecoration || decoration.shape != BoxShape.rectangle) {
    return false;
  }
  return (decoration.color?.a ?? 0) > 0 ||
      decoration.gradient != null ||
      decoration.border != null ||
      (decoration.boxShadow?.isNotEmpty ?? false);
}

bool _split(Widget w) =>
    w is Row ||
    w is Wrap ||
    w is Stack ||
    w is SliverGrid ||
    w is GridView ||
    w is Table ||
    w is PageView;

// Only suggest changes to outer insets in a single phone-width pane.
// A sidebar, nested card or tablet's reading column is not wasted space.
Rect? _phoneFrame(Element owner) {
  final view = owner.findAncestorWidgetOfExactType<View>()?.view;
  if (view == null) return null;
  final ratio = view.devicePixelRatio;
  final width = view.physicalSize.width / ratio;
  if (width < 300 || width > 600) return null;
  final safe = Rect.fromLTRB(
    view.viewPadding.left / ratio,
    0,
    width - view.viewPadding.right / ratio,
    view.physicalSize.height / ratio,
  );
  Rect? frame;
  var remaining = 40;
  owner.visitAncestorElements((parent) {
    final w = parent.widget;
    if (_split(w) ||
        w is Column ||
        w is Dialog ||
        w is Drawer ||
        w is BottomSheet ||
        w is Card) {
      return false;
    }
    if (w is Scrollable || w is Scaffold || baseTypeNameOf(w) == 'Scaffold') {
      if (w is Scrollable &&
          axisDirectionToAxis(w.axisDirection) != Axis.vertical) {
        return false;
      }
      final box = _bounds(parent);
      if (box != null && box.width >= safe.width - 2) {
        frame = box.intersect(safe);
      }
      return false;
    }
    return --remaining > 0;
  });
  return frame;
}

// The row itself often lives in a shared component. Prefer the local
// wrapper contributing the most horizontal padding on the way to this
// list. Report the row when a constraint or an ancestor sets its width.
Element _insetSource(_Panel row, Element owner) {
  var source = row.element;
  var largest = 0.0;
  var remaining = 40;
  row.element.visitAncestorElements((parent) {
    if (identical(parent, owner)) return false;
    final w = parent.widget;
    if (w is Padding && debugIsWidgetLocalCreation(w)) {
      final width = w.padding.horizontal;
      if (width.isFinite &&
          width > largest &&
          SourceLocator.locationOf(parent) != null) {
        largest = width;
        source = parent;
      }
    }
    return --remaining > 0;
  });
  return source;
}

extension _PanelReview on CompositionAuditor {
  void _collectPanel(Element element) {
    final widget = element.widget;
    final surface = _surface(widget);
    if (!surface &&
        !const {
          'ListTile',
          'SwitchListTile',
          'CheckboxListTile',
          'RadioListTile',
        }.contains(baseTypeNameOf(widget))) {
      return;
    }
    _panelsLeft--;
    var remaining = 40;
    element.visitAncestorElements((parent) {
      final outer = _panels[parent];
      if (outer != null) {
        if (surface && outer.surface) outer.inside ??= element;
        return false;
      }
      final w = parent.widget;
      if (_split(w)) return false;
      if (w is Column ||
          w is SliverList ||
          w is SliverFixedExtentList ||
          w is SliverReorderableList ||
          w is ListView) {
        final panel = _Panel(element, surface);
        _panels[element] = panel;
        (_panelGroups[parent] ??= []).add(panel);
        return false;
      }
      return --remaining > 0;
    });
  }

  void _reviewPanels() {
    for (final MapEntry(:key, :value) in _panelGroups.entries) {
      if (value.length < 3) continue;
      final run = <_Panel>[];
      void flush() {
        if (run.length >= 3) _panelRun(key, run);
        run.clear();
      }

      for (final panel in value) {
        final r = panel.bounds;
        if (r == null ||
            r.width < 144 ||
            r.height < 40 ||
            r.height > 280 ||
            !_fullyVisible(panel.element, r)) {
          flush();
          continue;
        }
        if (run.isNotEmpty) {
          final last = run.last;
          final gap = r.top - last.bounds!.bottom;
          if (gap < -0.5 || gap > 24 || last.surface != panel.surface) flush();
        }
        run.add(panel);
      }
      flush();
    }
  }

  void _panelRun(Element owner, List<_Panel> panels) {
    final rtl = Directionality.maybeOf(owner) == TextDirection.rtl;
    double median(List<double> v) => (v..sort())[v.length ~/ 2];
    final left = median([for (final p in panels) p.bounds!.left]);
    final right = median([for (final p in panels) p.bounds!.right]);
    final peers = <_Panel>[], others = <_Panel>[];
    for (final p in panels) {
      final r = p.bounds!;
      if ((r.left - left).abs() <= 1 && (r.right - right).abs() <= 1) {
        peers.add(p);
      } else {
        others.add(p);
      }
    }
    if (others.length == 1) {
      final odd = others.single;
      final box = odd.bounds!;
      final start = rtl ? right - box.right : box.left - left;
      final end = rtl ? box.left - left : right - box.right;
      if ((start.abs() >= 6 || end.abs() >= 6) &&
          start.abs() <= 64 &&
          end.abs() <= 64) {
        _suggest(
          'panelAlignment',
          _insetSource(odd, owner),
          'Row ${panels.indexOf(odd) + 1} width ${_dp(box.width)}dp vs ${_dp(right - left)}dp on ${peers.length} peers. Insets differ by ${_dp(start)}dp start, ${_dp(end)}dp end.',
        );
      }
    }
    // Three visible rows can include a single indented row at large
    // text. Only accept a two-row majority when all three have the same
    // excessive gutter problem. Measure decoration independently.
    if (others.length > 1) return;
    final frame = _phoneFrame(owner);
    if (frame != null && left >= frame.left - 1 && right <= frame.right + 1) {
      final start = rtl ? frame.right - right : left - frame.left;
      final end = rtl ? left - frame.left : frame.right - right;
      bool excessive(Rect r) {
        final a = r.left - frame.left, b = frame.right - r.right;
        final share = r.width / frame.width;
        return a >= -1 &&
            b >= -1 &&
            share >= .45 &&
            (share <= .72 || ((a - b).abs() >= 32 && (a >= 40 || b >= 40)));
      }

      if (peers.every((p) => excessive(p.bounds!)) &&
          (peers.length >= 3 || others.every((p) => excessive(p.bounds!)))) {
        _suggest(
          'panelGutters',
          _insetSource(peers.first, owner),
          '${peers.length} rows use ${_dp(right - left)} of ${_dp(frame.width)}dp. Start ${_dp(start)}dp, end ${_dp(end)}dp. Check parent and row padding.',
        );
      }
    }
    if (!panels.first.surface) return;
    final overhead = <double>[];
    for (final p in panels) {
      final child = p.inside;
      if (child == null) return;
      final outer = p.bounds!, inner = _bounds(child);
      if (inner == null ||
          inner.height < 40 ||
          !_fullyVisible(child, inner) ||
          inner.width < outer.width * .7 ||
          inner.height < outer.height * .55 ||
          inner.left < outer.left ||
          inner.top < outer.top ||
          inner.right > outer.right ||
          inner.bottom > outer.bottom ||
          outer.width - inner.width < 16 ||
          outer.height - inner.height < 8) {
        return;
      }
      overhead.add(outer.height - inner.height);
    }
    _suggest(
      'nestedPanels',
      panels.first.element,
      '${panels.length} decorated rows wrap another surface. Outer layers add ${_dp(overhead.reduce((a, b) => a + b))}dp in height. Preview one layer.',
    );
  }
}
