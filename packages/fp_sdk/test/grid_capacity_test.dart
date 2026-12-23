import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/grid_capacity.dart';

void main() {
  Widget grid({
    int? count = 25,
    double height = 250,
    Axis axis = Axis.vertical,
    ScrollController? controller,
  }) => MaterialApp(
    home: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: 320,
        height: height,
        child: GridView.builder(
          scrollDirection: axis,
          controller: controller,
          itemCount: count,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisExtent: 100,
          ),
          itemBuilder: (_, i) => Text('item $i'),
        ),
      ),
    ),
  );

  testWidgets('only fully visible cells count, with no new builds or scroll', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(grid(controller: controller));
    final count = find.byType(Text, skipOffstage: false).evaluate().length;
    expect(count, greaterThan(4));
    final cell = tester.element(find.text('item 0'));
    expect(gridCapacity(cell), {'total': 25, 'visible': 4});
    expect(controller.offset, 0);
    expect(find.byType(Text, skipOffstage: false).evaluate(), hasLength(count));
    controller.jumpTo(15);
    await tester.pumpAndSettle();
    expect(gridCapacity(cell), isNull);
  });

  testWidgets('handles incomplete last row and exact bottom edge', (
    tester,
  ) async {
    for (final n in [3, 4]) {
      await tester.pumpWidget(grid(count: n, height: 200));
      expect(gridCapacity(tester.element(find.text('item 1'))), {
        'visible': n,
        'total': n,
      });
    }
  });

  testWidgets(
    'unknown length, horizontal grids and other screens yield no comparison',
    (tester) async {
      for (final screen in [
        grid(count: null),
        grid(axis: Axis.horizontal),
        const MaterialApp(home: Text('item 0')),
      ]) {
        await tester.pumpWidget(screen);
        expect(gridCapacity(tester.element(find.text('item 0'))), isNull);
      }
    },
  );
}
