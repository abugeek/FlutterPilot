import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

Map _audit({int count = 3}) => UiHealthAuditor.audit(
  designQuality: true,
  designSpec: {
    if (count > 0)
      'composition': [
        {
          'check': 'sectionStack',
          'keys': List.generate(count * 2, (i) => 's$i'),
        },
      ],
  },
);

Widget _page({
  TextDirection direction = TextDirection.ltr,
  Set<String> issues = const {},
  int count = 3,
  bool flat = false,
  bool keyed = true,
  double inner = 8,
  double outer = 20,
}) {
  Key? key(int i) => keyed ? ValueKey('s$i') : null;
  Widget header(Widget child) => issues.contains('semantic')
      ? Semantics(header: true, child: child)
      : child;
  List<Widget> pair(int i) => [
    header(
      Text(
        'private title',
        key: key(2 * i),
        style: TextStyle(
          color: issues.contains('headingColor') && i == 1
              ? Colors.blue
              : Colors.black,
          fontSize: issues.contains('type') && i == 0 ? 19 : 16,
          fontWeight: issues.contains('flat')
              ? FontWeight.normal
              : FontWeight.w600,
        ),
      ),
    ),
    SizedBox(height: issues.contains('inside') && i == 1 ? 12 : inner),
    Opacity(
      opacity: issues.contains('opacity') && i == 2 ? 0.5 : 1,
      child: Text(
        i == 1 && issues.contains('wrap')
            ? 'private\nparagraph'
            : i == 1 && issues.contains('cut')
            ? 'private paragraph ' * 12
            : 'private paragraph',
        key: key(2 * i + 1),
        textAlign: issues.contains('align') && i == 1
            ? TextAlign.center
            : TextAlign.start,
        style: TextStyle(
          fontSize: 16,
          color: i == 0 && issues.contains('color') ? Colors.red : Colors.black,
        ),
        maxLines: issues.contains('cut') ? 1 : null,
        overflow: issues.contains('cut') ? TextOverflow.ellipsis : null,
      ),
    ),
  ];
  return MaterialApp(
    home: Scaffold(
      body: Directionality(
        textDirection: direction,
        child: SizedBox(
          width: 390,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < count; i++) ...[
                if (i > 0)
                  SizedBox(
                    height: issues.contains('outside') && i == 2
                        ? outer + 8
                        : outer,
                  ),
                if (i > 0 && issues.contains('divider')) const Divider(),
                if (flat)
                  ...pair(i)
                else
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: pair(i),
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('wrapped text keeps its gap in both reading directions', (
    tester,
  ) async {
    for (final direction in TextDirection.values) {
      for (final n in [2, 3, 6]) {
        await tester.pumpWidget(
          _page(
            direction: direction,
            issues: {'wrap'},
            count: n,
            inner: 4,
            outer: 12,
          ),
        );
        final row = _audit(count: n)['composition'].single;
        expect(row['passed'], isTrue, reason: jsonEncode(row));
        expect(_audit(count: 0)['sectionSpacing'], isNull);
      }
    }
  });
  for (final (kind, target, detail) in [
    ('cut', 3, 'clipped'),
    ('color', 1, '#'),
    ('opacity', 5, '#'),
    ('type', 0, '19dp'),
    ('align', 3, 'spread'),
    ('inside', 3, 'range'),
    ('outside', 4, 'range'),
    ('flat', 0, '16dp/400'),
  ]) {
    testWidgets('targets $kind without sending text', (tester) async {
      await tester.pumpWidget(
        _page(issues: {kind}, direction: TextDirection.rtl),
      );
      final row = _audit()['composition'].single;
      expect(row['passed'], isFalse, reason: jsonEncode(row));
      expect(row['targetIndex'], target);
      expect(row['referenceIndex'], isNot(target));
      expect(row['actual'], contains(detail));
      expect(row['actual'].length, lessThanOrEqualTo(160));
      expect(row['expected'].length, lessThanOrEqualTo(160));
      expect(jsonEncode(row), isNot(contains('private')));
    });
  }
  testWidgets('includes independent problems with one concrete source pair', (
    tester,
  ) async {
    await tester.pumpWidget(
      _page(
        outer: 4,
        issues: {'color', 'type', 'flat', 'align', 'headingColor'},
      ),
    );
    final row = _audit()['composition'].single;
    expect(row['targetIndex'], 2);
    expect(row['referenceIndex'], 1);
    expect(row['source'], isNotEmpty);
    expect(row['actual'], contains('4dp between sections'));
    expect(
      row['actual'],
      contains(
        'heading 2 hierarchy/color, body 2 alignment, heading 1 type, body 1 color',
      ),
    );
    expect(row['actual'].length, lessThanOrEqualTo(160));
  });
  testWidgets(
    'automatic grouping requires repeated evidence and skips declared pairs',
    (tester) async {
      for (final flat in [true, false]) {
        for (final outer in [4.0, 8.0]) {
          await tester.pumpWidget(_page(flat: flat, outer: outer));
          final measured = _audit();
          expect(measured['composition'].single['passed'], isFalse);
          expect(measured['sectionSpacing'], isNull);
          await tester.pumpWidget(
            _page(
              flat: flat,
              keyed: false,
              outer: outer,
              issues: flat ? {'semantic'} : {},
            ),
          );
          final hint = _audit(count: 0)['sectionSpacing'].single;
          expect(hint['details'], contains('8/8dp within'));
          expect(jsonEncode(hint), isNot(contains('private')));
        }
      }
      for (final variant in [
        _page(count: 2, outer: 4),
        _page(outer: 4, issues: {'divider'}),
        _page(outer: 4, issues: {'flat'}),
        _page(outer: 4, issues: {'type'}),
        _page(outer: 4, issues: {'cut'}),
        _page(outer: 12),
      ]) {
        await tester.pumpWidget(variant);
        expect(_audit(count: 0)['sectionSpacing'], isNull);
      }
    },
  );
  testWidgets(
    'explicit proximity uses both adjacent inner gaps and half-dp tolerance',
    (tester) async {
      for (final (inner, outer, pass) in [
        (4.0, 11.5, true),
        (16.0, 23.0, false),
        (3.0, 32.0, false),
        (17.0, 32.0, false),
      ]) {
        await tester.pumpWidget(_page(inner: inner, outer: outer));
        expect(_audit()['composition'].single['passed'], pass);
      }
      await tester.pumpWidget(_page(issues: {'inside'}, outer: 16));
      expect(
        _audit()['composition'].single['actual'],
        contains('8/12dp within'),
      );
      expect(
        _audit(count: 4)['composition'].single['reason'],
        contains('0 visible matches'),
      );
    },
  );
}
