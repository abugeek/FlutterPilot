import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  // A status card draws its fill level with a LinearProgressIndicator:
  // every action on that screen was answered with "still loading".
  testWidgets('a progress bar with a value is a gauge, not loading', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: LinearProgressIndicator(value: 0.62)),
      ),
    );
    expect(FlutterPilot.debugProgressShowing(), isFalse);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: CircularProgressIndicator())),
    );
    expect(FlutterPilot.debugProgressShowing(), isTrue);
  });
}
