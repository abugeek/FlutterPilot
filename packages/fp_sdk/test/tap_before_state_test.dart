import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    final print = debugPrint;
    FlutterPilot.initialize();
    debugPrint = print;
  });

  // Counted as a change, the scroll ended the wait for a page that opens a
  // moment after the tap.
  testWidgets("scrolling to a button is not the tap's effect", (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                const Text('Top'),
                const SizedBox(height: 3000),
                TextButton(onPressed: () => taps++, child: const Text('Far')),
              ],
            ),
          ),
        ),
      ),
    );

    Map<String, dynamic>? body;
    await tester.runAsync(() async {
      final call = FlutterPilot.debugCallExtension(
        'ext.flutterpilot.tapWidget',
        {'key': 'Far'},
      ).then((r) => body = jsonDecode(r.result!) as Map<String, dynamic>);
      for (var i = 0; i < 400 && body == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await call;
    });

    expect(taps, 1);
    expect(tester.getTopLeft(find.text('Top')).dy, lessThan(0));
    expect(
      (body!['delta'] as Map)['widgetDiff'],
      containsPair('hasChanges', false),
    );
  });
}
