import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

void main() {
  const long = 'Choose what other people can see about you on this page.';

  Future<List<String>> issues(
    WidgetTester tester, {
    double title = 22,
    Widget? extra,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            title: Text('Privacy', style: TextStyle(fontSize: title)),
          ),
          body: Column(
            children: [
              const Text(long, style: TextStyle(fontSize: 14)),
              ?extra,
            ],
          ),
        ),
      ),
    );
    return [
      for (final f in UiHealthAuditor.audit()['textSizes'] as List)
        '${f['text']}: ${f['issue']}',
    ];
  }

  testWidgets('usual sizes, and a tiny badge count, are fine', (t) async {
    expect(
      await issues(t, extra: const Text('99+', style: TextStyle(fontSize: 8))),
      isEmpty,
    );
  });

  testWidgets('a heading smaller than the body text is named', (t) async {
    final found = await issues(t, title: 11);
    expect(found.single, startsWith('Privacy: a heading of 11 sp'));
  });

  testWidgets('text too small to read is named', (t) async {
    final found = await issues(
      t,
      extra: const Text('Last synced', style: TextStyle(fontSize: 9)),
    );
    expect(found.single, startsWith('Last synced: 9 sp'));
  });
}
