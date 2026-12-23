import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

Map _audit() => UiHealthAuditor.audit(designQuality: true);

Widget _page(
  Widget child, {
  double scale = 1,
  TextDirection direction = TextDirection.ltr,
}) => MaterialApp(
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(
        size: const Size(800, 600),
        textScaler: TextScaler.linear(scale),
      ),
      child: Directionality(textDirection: direction, child: child),
    ),
  ),
);

void main() {
  testWidgets('a single orphan letter is visible but deserves review', (
    tester,
  ) async {
    Widget cell(String word, double width) => _page(
      SizedBox(
        width: width,
        child: Text(
          word,
          style: const TextStyle(fontSize: 16, letterSpacing: 0),
        ),
      ),
    );
    await tester.pumpWidget(cell('Temperature', 164));
    final hint = _audit()['narrowText'].single;
    expect(hint['details'], contains('11-letter word'));
    expect(jsonEncode(hint), isNot(contains('Temperature')));
    for (final word in [
      'TemperatureX',
      'Temperature!',
      'Temperatur\ne',
      'Temperature2',
    ]) {
      await tester.pumpWidget(cell(word, 164));
      expect(_audit()['narrowText'], isNull);
    }
    await tester.pumpWidget(cell('Temperature', 180));
    expect(_audit()['narrowText'], isNull);
  });
  testWidgets('grid captions can lose a line without exceeding maxLines', (
    tester,
  ) async {
    Widget grid(double height, {TextOverflow overflow = TextOverflow.clip}) =>
        _page(
          GridView.count(
            crossAxisCount: 4,
            mainAxisExtent: height,
            children: [
              for (var i = 0; i < 3; i++)
                Text(
                  'private\ncaption',
                  style: const TextStyle(fontSize: 16, height: 1),
                  maxLines: 2,
                  overflow: overflow,
                ),
            ],
          ),
          scale: 1.5,
        );
    await tester.pumpWidget(grid(32));
    final result = _audit();
    expect(result['clippedText'], isEmpty);
    final hint = result['textHeight'].single;
    expect(hint['source'], contains('screen_composition_test.dart:'));
    expect(hint['count'], 3);
    expect(hint['details'], contains('grid caption'));
    expect(hint['details'], contains('32dp'));
    expect(jsonEncode(hint), isNot(contains('private')));
    expect(UiHealthAuditor.audit()['textHeight'], isNull);
    await tester.pumpWidget(grid(64));
    expect(_audit()['textHeight'], isNull);
    await tester.pumpWidget(grid(32, overflow: TextOverflow.visible));
    expect(_audit()['textHeight'], isNull);
  });
  testWidgets(
    'unintentional wrapping excludes deliberate breaks and hidden labels',
    (tester) async {
      const copy = 'private secret copy in pane';
      Widget screen(double width, {String text = copy, bool hidden = false}) =>
          _page(
            Opacity(
              opacity: hidden ? 0 : 1,
              child: SizedBox(
                width: width,
                child: Text(text, style: const TextStyle(fontSize: 16)),
              ),
            ),
          );
      await tester.pumpWidget(screen(80));
      final hint = _audit()['narrowText'].single;
      expect(hint['details'], contains('lines in 80dp'));
      expect(jsonEncode(hint), isNot(contains('private')));
      await tester.pumpWidget(screen(80, hidden: true));
      expect(_audit()['narrowText'], isNull);
      await tester.pumpWidget(
        screen(80, text: 'private\nsecret\ncopy\nin\npane'),
      );
      expect(_audit()['narrowText'], isNull);
      await tester.pumpWidget(screen(500));
      expect(_audit()['narrowText'], isNull);
    },
  );
  testWidgets(
    'measure selectable labels after fitting and local text scaling',
    (tester) async {
      Widget label({
        double width = 360,
        bool fixed = false,
        bool? selected = false,
        double scale = 2,
      }) => _page(
        Semantics(
          button: true,
          selected: selected,
          child: SizedBox(
            width: width,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'private',
                textScaler: fixed ? TextScaler.noScaling : null,
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ),
        ),
        scale: scale,
      );
      await tester.pumpWidget(label(fixed: true));
      final hint = _audit()['smallNavigation'].single;
      expect(hint['details'], contains('14dp vs 28dp'));
      expect(jsonEncode(hint), isNot(contains('private')));
      await tester.pumpWidget(label(width: 80, selected: true));
      expect(_audit()['smallNavigation'], hasLength(1));
      await tester.pumpWidget(label());
      expect(_audit()['smallNavigation'], isNull);
      await tester.pumpWidget(label(fixed: true, selected: null));
      expect(_audit()['smallNavigation'], isNull);
      await tester.pumpWidget(label(fixed: true, scale: 1));
      expect(_audit()['smallNavigation'], isNull);
    },
  );
  for (final direction in TextDirection.values) {
    testWidgets('one odd inset in stacked fields, $direction', (tester) async {
      Widget fields(List<double> insets) => _page(
        SizedBox(
          width: 360,
          child: Form(
            child: Column(
              children: [
                for (final inset in insets)
                  Padding(
                    padding: EdgeInsetsDirectional.only(start: inset),
                    child: TextFormField(),
                  ),
              ],
            ),
          ),
        ),
        direction: direction,
      );
      await tester.pumpWidget(fields([8, 20, 8]));
      final hint = _audit()['fieldAlignment'].single;
      expect(hint['details'], contains('field 2'));
      expect(hint['details'], contains('start 12dp, end 0dp'));
      for (final sample in <List<double>>[
        [8, 8, 8],
        [8, 10, 8],
        [8, 88, 8],
        [8, 20],
        [8, 20, 8, 20],
      ]) {
        await tester.pumpWidget(fields(sample));
        expect(_audit()['fieldAlignment'], isNull);
      }
    });
  }
  testWidgets('independent stacks and horizontal groups do not form a cohort', (
    tester,
  ) async {
    Widget field(double width) =>
        SizedBox(width: width, child: const TextField());
    await tester.pumpWidget(
      _page(
        Column(
          children: [
            Row(children: [field(170), field(182), field(170)]),
            Column(children: [field(180), field(180)]),
            Column(children: [field(168)]),
          ],
        ),
      ),
    );
    expect(_audit()['fieldAlignment'], isNull);
  });
  testWidgets(
    'a wrapped semantic heading still compares to the following body',
    (tester) async {
      Widget section(bool header) => _page(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: header,
              child: const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text('title'),
              ),
            ),
            const Text('explanation'),
          ],
        ),
      );
      await tester.pumpWidget(section(true));
      expect(_audit()['weakHierarchy'], hasLength(1));
      await tester.pumpWidget(section(false));
      expect(_audit()['weakHierarchy'], isNull);
    },
  );
}
