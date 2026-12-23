import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

const _keys = ['title', 'body'];
const _rules = [
  {'check': 'hierarchy', 'keys': _keys},
  {'check': 'start', 'keys': _keys},
  {'check': 'gapY', 'keys': _keys, 'dp': 8},
  {
    'check': 'maxWidth',
    'keys': ['body'],
    'dp': 30,
  },
];

Map _audit([List rules = _rules]) => UiHealthAuditor.audit(
  designQuality: true,
  designSpec: {if (rules.isNotEmpty) 'composition': rules},
);

Widget _page(Widget child, {TextDirection direction = TextDirection.ltr}) =>
    MaterialApp(
      home: Scaffold(
        body: Directionality(textDirection: direction, child: child),
      ),
    );

void main() {
  testWidgets('a dialog hides keys on the covered route', (tester) async {
    await tester.pumpWidget(
      _page(const Text('Behind', key: ValueKey('title'))),
    );
    showDialog<void>(
      context: tester.element(find.text('Behind')),
      builder: (_) => const Dialog(child: Text('Front', key: ValueKey('body'))),
    );
    await tester.pumpAndSettle();
    final rows =
        _audit([
              {
                'check': 'maxWidth',
                'keys': ['title'],
                'dp': 800,
              },
              {
                'check': 'maxWidth',
                'keys': ['body'],
                'dp': 800,
              },
            ])['composition']
            as List;
    expect(rows.first['reason'], contains('0 visible'));
    expect(rows.last['passed'], isTrue);
  });

  testWidgets('reports hierarchy, source and measured offsets without text', (
    tester,
  ) async {
    await tester.pumpWidget(
      _page(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: const Text('confidential', key: ValueKey('title')),
            ),
            const SizedBox(height: 8),
            const Text('private data', key: ValueKey('body')),
          ],
        ),
      ),
    );
    final audit = _audit();
    final rows = audit['composition'] as List;
    expect(rows.map((r) => r['passed']), [false, true, true, false]);
    expect(rows[0]['actual'], contains('dp/400 vs'));
    expect(rows[0]['expected'], contains('textTheme.'));
    expect(rows[0]['source'], contains('composition_auditor_test.dart:'));
    expect(rows[2]['actual'], '8dp');
    expect(audit['weakHierarchy'], hasLength(1));
    expect(
      jsonEncode([rows, audit['weakHierarchy']]),
      isNot(matches('confidential|private data')),
    );
  });

  testWidgets(
    'accepts heavier peer at equal scale, flags only shifted edge and gap',
    (tester) async {
      await tester.pumpWidget(
        _page(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: const Text(
                  'A',
                  key: ValueKey('title'),
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const Padding(
                padding: EdgeInsetsDirectional.only(top: 12, start: 4),
                child: Text('B', key: ValueKey('body')),
              ),
            ],
          ),
          direction: TextDirection.rtl,
        ),
      );
      final audit = _audit();
      final rows = audit['composition'] as List;
      expect(rows.map((r) => r['passed']), [true, false, false, true]);
      expect(rows[1]['actual'], '-4dp');
      expect(rows[2]['actual'], '12dp');
      expect(audit.containsKey('weakHierarchy'), isFalse);
    },
  );

  testWidgets('uses reading order for horizontal gaps and half-dp tolerance', (
    tester,
  ) async {
    await tester.pumpWidget(
      _page(
        const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 20, height: 10, key: ValueKey('title')),
            SizedBox(width: 8.49),
            SizedBox(width: 30, height: 10, key: ValueKey('body')),
          ],
        ),
        direction: TextDirection.rtl,
      ),
    );
    final rows =
        _audit([
              {'check': 'top', 'keys': _keys},
              {'check': 'gapX', 'keys': _keys, 'dp': 8},
              {'check': 'gapX', 'keys': _keys.reversed.toList(), 'dp': 8},
              _rules.first,
            ])['composition']
            as List;
    expect(rows.map((r) => r['passed']), [true, true, false, null]);
    expect(rows.last['reason'], contains('plain Text'));
  });

  testWidgets('hidden, ambiguous and absent keys never pass', (tester) async {
    await tester.pumpWidget(
      _page(
        const Column(
          children: [
            Opacity(opacity: 0, child: Text('x', key: ValueKey('title'))),
            Padding(
              padding: EdgeInsets.all(2),
              child: Text('y', key: ValueKey('body')),
            ),
            Center(child: Text('z', key: ValueKey('body'))),
          ],
        ),
      ),
    );
    final rows = _audit()['composition'] as List;
    expect(rows.first['reason'], contains('0 visible'));
    expect(rows.last['reason'], contains('2 visible'));
    expect(rows.every((r) => r['passed'] == null), isTrue);
  });

  testWidgets('only suggests a small isolated outlier across repeated peers', (
    tester,
  ) async {
    for (final gap in [8.0, 12.0, 32.0]) {
      await tester.pumpWidget(
        _page(
          Column(
            children: [
              for (var i = 0; i < 5; i++) ...[
                if (i > 0) SizedBox(height: i == 3 ? gap : 8),
                Text('Item $i'),
              ],
            ],
          ),
        ),
      );
      final audit = _audit([]);
      if (gap == 12) {
        expect(
          audit['unevenGaps'].single['details'],
          contains('12dp, 3 peers use 8dp'),
        );
      } else {
        expect(audit.containsKey('unevenGaps'), isFalse);
      }
      expect(audit.containsKey('composition'), isFalse);
    }
  });
}
