import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

void main() {
  testWidgets('reviews the app scale, not fixed grid or framework values', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            spacing: 6,
            children: [
              for (var i = 0; i < 2; i++)
                Container(
                  margin: const EdgeInsetsDirectional.only(start: 11),
                  padding: const EdgeInsets.all(6),
                  decoration: const BoxDecoration(
                    color: Color(0xff224466),
                    borderRadius: BorderRadius.only(
                      bottomRight: Radius.circular(9),
                    ),
                  ),
                  child: const Text(
                    'Card',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              const SizedBox(height: 7),
              const SizedBox(height: 37, width: 13),
              const Offstage(
                child: Text(
                  'hidden',
                  style: TextStyle(fontSize: 77, color: Color(0xff123456)),
                ),
              ),
              const Wrap(
                spacing: 6,
                runSpacing: 12,
                children: [Chip(label: Text('ok'))],
              ),
            ],
          ),
        ),
      ),
    );
    final result = UiHealthAuditor.audit(
      designQuality: true,
      designSpec: const {
        'spacing': [6, 12],
        'radii': [9],
        'colors': ['#FF224466'],
        'fontSizes': [14, 15.5],
      },
    );
    expect(result['offGridRadii'], isEmpty);
    expect(result['unthemedColors'], isEmpty);
    expect(result['spacingGridIssues'], isEmpty);
    final design = result['design'] as Map;
    expect(design['values']['fontSizes']['15.5sp/600'], 2);
    expect(design['values']['spacing'], {'6': 4, '11': 2, '7': 1, '12': 1});
    expect(design['values']['radii'], {'9': 2});
    expect(design['values']['colors'], {'#FF224466': 2});
    expect(design['scheme']['primary'], startsWith('#'));
    final rows = (design['mismatches'] as List).cast<Map>();
    expect(rows.map((row) => row['details']), ['margin 11', 'gap 7']);
    expect(rows.first['count'], 2);
    expect(rows.first['source'], contains('design_review_test.dart'));
    expect(design['mismatchCount'], 2);
    expect(UiHealthAuditor.audit(), isNot(contains('design')));
  });

  testWidgets(
    'explicit values override theme, grid and inherited size defaults',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DefaultTextStyle(
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text('Title'),
              ),
            ),
          ),
        ),
      );
      final design = UiHealthAuditor.audit(
        designQuality: true,
        designSpec: const {
          'radii': [10],
          'colors': ['#FFAABBCC'],
          'fontSizes': [14, 20],
        },
      )['design'];
      expect((design['mismatches'] as List).map((m) => m['details']), [
        'fill #FFFFFFFF',
        'radius 12',
        'type 22sp/700',
      ]);
    },
  );

  testWidgets('bounded examples retain true number of distinct deviations', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            for (var n = 1; n <= 20; n++) SizedBox(height: n.toDouble()),
          ],
        ),
      ),
    );
    final design = UiHealthAuditor.audit(
      designQuality: true,
      designSpec: const {
        'spacing': [24],
      },
    )['design'];
    expect(design['values']['spacing'], hasLength(10));
    expect(design['distinct']['spacing'], 20);
    expect(design['mismatches'], hasLength(15));
    expect(design['mismatchCount'], 20);
  });
  testWidgets('only a floating button over text runs is reported', (
    tester,
  ) async {
    Future<List> overlaps({bool left = false, bool ignore = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 16,
                  bottom: 30,
                  child: Text(
                    'A label under the button',
                    textAlign: left ? TextAlign.left : TextAlign.right,
                  ),
                ),
              ],
            ),
            floatingActionButton: IgnorePointer(
              ignoring: ignore,
              child: FloatingActionButton.extended(
                onPressed: () {},
                label: const Text('Add todo'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return UiHealthAuditor.audit(designQuality: true)['coveredText'] as List;
    }

    expect(
      (await overlaps()).single['source'],
      contains('design_review_test.dart'),
    );
    expect(await overlaps(left: true), isEmpty);
    expect(await overlaps(ignore: true), isEmpty);
  });
}
