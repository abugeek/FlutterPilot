import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

Widget _grid({
  double extent = 180,
  double height = 444,
  int? count = 12,
  bool mixed = false,
  bool clipped = false,
  bool reverse = false,
  bool rtl = false,
  bool heroes = false,
  double gap = 0,
  double scale = 1,
  double offset = 0,
  List<int> shifted = const [],
  double shift = 8,
  ValueChanged<int>? built,
}) => MaterialApp(
  home: Scaffold(
    body: Directionality(
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      child: SizedBox(
        width: 360,
        height: height,
        child: GridView.builder(
          reverse: reverse,
          controller: ScrollController(initialScrollOffset: offset),
          padding: EdgeInsets.zero,
          itemCount: count,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisExtent: extent,
            mainAxisSpacing: gap,
          ),
          itemBuilder: (context, i) {
            built?.call(i);
            Widget wrap(String name, Widget child) =>
                heroes ? Hero(tag: '$name$i', child: child) : child;
            return Column(
              spacing: 12,
              children: [
                Expanded(
                  flex: 6,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: shifted.contains(i) ? 2 * shift : 0,
                      ),
                      child: wrap('icon', Icon(Icons.home, size: 48)),
                    ),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: wrap(
                    'label',
                    Text(
                      clipped
                          ? 'private label that is far too long to fit in one line'
                          : 'private',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      textScaler: TextScaler.linear(scale),
                      style: const TextStyle(fontSize: 14, height: 1),
                    ),
                  ),
                ),
                if (mixed && i == 1) const SizedBox.shrink(),
              ],
            );
          },
        ),
      ),
    ),
  ),
);

void main() {
  Future<Map> read(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(page);
    await tester.pumpAndSettle();
    final result = UiHealthAuditor.audit(designQuality: true);
    for (final key in ['gridSpace', 'gridAlignment']) {
      expect(result[key].toString(), isNot(contains('private')));
    }
    return result;
  }

  testWidgets(
    'sparse grid uses measured lines, reserves row gaps and ignores cached cells',
    (tester) async {
      var built = 0;
      final result = await read(
        tester,
        _grid(gap: 6, heroes: true, built: (_) => built++),
      );
      final before = built;
      final hint = result['gridSpace'].single;
      expect(hint['details'], contains('4 tiles'));
      expect(hint['details'], contains('144dp rows for 3 visible rows'));
      expect(hint['source'], contains('grid_composition_test.dart'));
      expect(result['gridAlignment'], isNull);
      expect(UiHealthAuditor.audit()['gridSpace'], isNull);
      UiHealthAuditor.audit(designQuality: true);
      expect(built, before);
    },
  );
  testWidgets('no advice for short, unknown, dense or heterogeneous grids', (
    tester,
  ) async {
    for (final page in [
      _grid(count: 4),
      _grid(count: 5),
      _grid(count: null),
      _grid(mixed: true),
      _grid(clipped: true),
      _grid(extent: 120),
      _grid(reverse: true),
      _grid(height: 350),
      _grid(scale: 4),
      _grid(offset: 25),
    ]) {
      await tester.pumpWidget(const SizedBox.shrink());
      expect((await read(tester, page))['gridSpace'], isNull);
    }
  });
  testWidgets(
    'one misaligned icon in a full row reports a physical direction',
    (tester) async {
      for (final rtl in [false, true]) {
        final result = await read(tester, _grid(shifted: [1], rtl: rtl));
        expect(
          result['gridAlignment'].single['details'],
          contains(rtl ? 'Row 1, column 1' : 'Row 1, column 2'),
        );
        expect(
          result['gridAlignment'].single['details'],
          contains(rtl ? '8dp left' : '8dp right'),
        );
      }
    },
  );
  testWidgets('optical offsets, variants and partial rows are excluded', (
    tester,
  ) async {
    for (final page in [
      _grid(shifted: [1], shift: 2),
      _grid(shifted: [1], shift: 20),
      _grid(shifted: [0, 1]),
      _grid(shifted: [4]),
      _grid(shifted: [0], mixed: true),
    ]) {
      expect((await read(tester, page))['gridAlignment'], isNull);
    }
  });
}
