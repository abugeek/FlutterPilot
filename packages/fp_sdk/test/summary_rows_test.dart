import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

const keys = ['a', 'b', 'c', 'd', 'e', 'f'];
Map _audit({bool explicit = true}) => UiHealthAuditor.audit(
  designQuality: true,
  designSpec: {
    if (explicit)
      'composition': [
        {'check': 'summaryRows', 'keys': keys},
      ],
  },
);

Widget _page({
  String issue = '',
  TextDirection direction = TextDirection.ltr,
  bool keyed = true,
  int count = 3,
}) {
  Key? key(int i) => keyed ? ValueKey(keys[i]) : null;
  Widget label(int row) => Text(
    row == 1 && issue == 'cut'
        ? 'private caption ' * 10
        : (row == 1 && issue == 'wrap'
              ? 'private\ncaption'
              : 'private caption'),
    key: key(row * 2),
    maxLines: issue == 'cut' ? 1 : null,
    overflow: issue == 'cut' ? TextOverflow.ellipsis : null,
    textAlign: issue == 'alignment' && row == 1
        ? TextAlign.center
        : TextAlign.start,
    style: TextStyle(
      fontSize: 16,
      fontWeight: row == 2 && issue == 'weight'
          ? FontWeight.w700
          : FontWeight.w400,
    ),
  );
  Widget value(int row) => Opacity(
    opacity: issue == 'alpha' && row == 1 ? 0.6 : 1,
    child: Text(
      issue == 'nonnumeric' ? 'active' : ['1', '22', '333'][row % 3],
      key: key(row * 2 + 1),
      style: TextStyle(
        fontSize: 18,
        color: issue == 'tint' && row == 0 ? Colors.orange : Colors.blue,
      ),
    ),
  );
  return MaterialApp(
    home: Scaffold(
      body: Directionality(
        textDirection: direction,
        child: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var row = 0; row < count; row++) ...[
                if (row > 0)
                  SizedBox(height: row == 1 && issue == 'spacing' ? 20 : 10),
                MergeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Expanded(child: label(row)),
                        const SizedBox(width: 12),
                        value(row),
                      ],
                    ),
                  ),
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
  testWidgets(
    'uses logical leading and trailing edges, handles wrapping and varying digit widths',
    (tester) async {
      for (final dir in TextDirection.values) {
        await tester.pumpWidget(_page(direction: dir, issue: 'wrap'));
        final data = _audit();
        expect(
          data['composition'].single['passed'],
          isTrue,
          reason: jsonEncode(data['composition']),
        );
        expect(_audit(explicit: false)['summaryDrift'], isNull);
      }
    },
  );
  for (final (issue, index, detail) in [
    ('tint', 1, '#'),
    ('alpha', 3, '#'),
    ('alignment', 2, 'spread'),
    ('spacing', 2, 'gap'),
    ('weight', 4, '700'),
    ('cut', 2, 'clipped'),
  ]) {
    testWidgets('identifies $issue by index without returning app copy', (
      tester,
    ) async {
      await tester.pumpWidget(_page(issue: issue));
      final result = _audit();
      final finding = result['composition'].single;
      expect(finding['passed'], isFalse, reason: jsonEncode(finding));
      expect(finding['targetIndex'], index);
      expect(finding['referenceIndex'], isNot(index));
      expect(finding['actual'], contains(detail));
      expect(jsonEncode(finding), isNot(contains('private caption')));
      expect(result['summaryDrift'], isNull);
      await tester.pumpWidget(_page(issue: issue, keyed: false));
      final auto = _audit(explicit: false)['summaryDrift'];
      expect(auto, hasLength(1));
      expect(auto.single['details'], contains(detail));
      expect(jsonEncode(auto), isNot(contains('private caption')));
    });
  }
  testWidgets('skips unsupported groups and does not invent a missing row', (
    tester,
  ) async {
    await tester.pumpWidget(_page(issue: 'tint', count: 2));
    expect(
      _audit()['composition'].single['reason'],
      contains('0 visible matches'),
    );
    expect(_audit(explicit: false)['summaryDrift'], isNull);
    await tester.pumpWidget(_page(issue: 'tint', keyed: false, count: 7));
    expect(_audit(explicit: false)['summaryDrift'], isNull);
    await tester.pumpWidget(_page(issue: 'nonnumeric', keyed: false));
    expect(_audit(explicit: false)['summaryDrift'], isNull);
  });

  testWidgets('a scrollable dialog title is never treated as a fourth label', (
    tester,
  ) async {
    Widget row(String text, double size) => Row(
      children: [
        Expanded(
          child: Text(text, style: TextStyle(fontSize: size)),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlertDialog(
            scrollable: true,
            title: row('Title', 22),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [for (var i = 0; i < 3; i++) row('Label', 14)],
            ),
          ),
        ),
      ),
    );
    final data = UiHealthAuditor.audit(designQuality: true, conventions: true);
    expect(data['peerDrift'], isNull);
    final roles = (data['conventions']['rows'] as List).map((s) => s['role']);
    expect(roles.any((r) => r.startsWith('Header/Row/Expanded/Text')), isTrue);
  });
}
