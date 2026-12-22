import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

class _ValueRow extends StatelessWidget {
  const _ValueRow(this.inset, {this.color = Colors.red});
  final double inset;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
    child: Text(
      'private draft',
      key: const ValueKey('private.key'),
      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: color),
    ),
  );
}

Map _read({bool samples = true}) =>
    UiHealthAuditor.audit(designQuality: true, conventions: samples);

void main() {
  testWidgets(
    'a selected or disabled tab can intentionally differ from its peers',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                for (var i = 0; i < 6; i++)
                  Semantics(
                    selected: i == 0,
                    enabled: i != 1,
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: FittedBox(
                        child: Text(
                          'tab',
                          style: TextStyle(
                            fontWeight: i == 0
                                ? FontWeight.w700
                                : i == 1
                                ? FontWeight.w400
                                : FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      final data = _read();
      expect(data['peerDrift'], isNull);
      final roles = (data['conventions']['rows'] as List)
          .where((r) => r['property'] == 'type')
          .map((r) => r['role']);
      expect(roles, hasLength(3));
      expect(roles.any((s) => s.startsWith('Selected/')), isTrue);
      expect(roles.any((s) => s.startsWith('Disabled/')), isTrue);
    },
  );

  testWidgets('learns only visible instances, never keys or text', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              _ValueRow(15),
              _ValueRow(15),
              _ValueRow(15),
              Offstage(child: _ValueRow(4)),
              Opacity(opacity: 0, child: _ValueRow(4)),
            ],
          ),
        ),
      ),
    );
    final report = _read();
    final sample = report['conventions'];
    expect(sample['truncated'], isFalse);
    final rows = sample['rows'] as List;
    final padding = rows.singleWhere((r) => r['property'] == 'padding');
    expect(padding['role'], contains('_ValueRow/Padding/Text'));
    expect(padding['value'], '[15,8,15,8]');
    expect(padding['count'], 3);
    expect(padding['source'], contains('design_conventions_test.dart:'));
    expect(
      rows.singleWhere((r) => r['property'] == 'type')['value'],
      '15sp/500',
    );
    expect(jsonEncode(sample), isNot(contains('private')));
    expect(report.containsKey('peerDrift'), isFalse);
    expect(_read(samples: false).containsKey('conventions'), isFalse);
    expect(UiHealthAuditor.audit().containsKey('conventions'), isFalse);
  });

  testWidgets(
    'one geometry outlier produces advice but state colors and split groups do not',
    (tester) async {
      for (final majority in [2, 3, 4]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  for (int i = 0; i < majority; i++) const _ValueRow(16),
                  for (int i = majority; i < 4; i++)
                    const _ValueRow(20, color: Colors.green),
                ],
              ),
            ),
          ),
        );
        final report = _read(samples: false);
        if (majority == 3) {
          expect(
            report['peerDrift'].single['details'],
            contains('[20,8,20,8], 3 peers use [16,8,16,8]'),
          );
        } else {
          expect(report.containsKey('peerDrift'), isFalse);
        }
      }
    },
  );

  testWidgets('respects local brightness and text direction', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const _ValueRow(16),
              const _ValueRow(16),
              const _ValueRow(16),
              Theme(
                data: ThemeData.dark(),
                child: const Directionality(
                  textDirection: TextDirection.rtl,
                  child: _ValueRow(20),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final data = _read();
    expect(data['peerDrift'], isNull);
    final rows = (data['conventions']['rows'] as List).where(
      (r) => r['property'] == 'padding',
    );
    expect(rows, hasLength(2));
    expect(rows.last['role'], contains('dark rtl'));
  });
}
