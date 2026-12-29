import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  group('Next-Gen Autonomous Suite Tests', () {
    testWidgets(
      'finder never guesses: near-misses and ambiguous substrings fail',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ElevatedButton(
                    onPressed: () {},
                    child: const Text('Create New Account'),
                  ),
                  TextButton(onPressed: () {}, child: const Text('Save draft')),
                  TextButton(
                    onPressed: () {},
                    child: const Text('Save and exit'),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(
          PilotWidgetInspector.findElement('Create New Account'),
          isNotNull,
        );
        // A similar label is not the same button; report not-found instead.
        expect(PilotWidgetInspector.findElement('Create Account'), isNull);
        // Unique substring is fine.
        expect(PilotWidgetInspector.findElement('New Account'), isNotNull);
        // Two different buttons contain "Save": refuse and explain.
        expect(PilotWidgetInspector.findElement('Save'), isNull);
        expect(PilotWidgetInspector.lastAmbiguity, contains('Save draft'));
        expect(PilotWidgetInspector.lastMatchPartial, isTrue);
      },
    );

    testWidgets('a tap needs one visible button, ignoring nested handlers', (
      tester,
    ) async {
      Widget add(int i) => FilledButton(
        key: ValueKey('add$i'),
        onPressed: () {},
        child: const Text('Add'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Column(children: [add(1), add(2)])),
        ),
      );
      expect(PilotWidgetInspector.findElement('Add'), isNotNull);
      expect(PilotWidgetInspector.findElement('Add', forTap: true), isNull);
      expect(PilotWidgetInspector.lastAmbiguity, contains('add1, add2'));
      expect(PilotWidgetInspector.lastMatchPartial, isFalse);
      expect(
        PilotWidgetInspector.findElement("FilledButton['Add']", forTap: true),
        isNull,
      );
      expect(PilotWidgetInspector.lastAmbiguity, contains('add1, add2'));
      expect(PilotWidgetInspector.findElement('Ad', forTap: true), isNull);
      expect(PilotWidgetInspector.lastMatchPartial, isTrue);
      expect(
        PilotWidgetInspector.findElement('add2', forTap: true)?.widget.key,
        const ValueKey('add2'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                add(1),
                Offstage(child: add(2)),
              ],
            ),
          ),
        ),
      );
      expect(
        PilotWidgetInspector.findElement('Add', forTap: true)?.widget.key,
        const ValueKey('add1'),
      );
    });

    testWidgets('finder ignores routes covered by an opaque route', (
      tester,
    ) async {
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('Home page')),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Details')),
        ),
      );
      await tester.pumpAndSettle();

      expect(PilotWidgetInspector.findElement('Details'), isNotNull);
      expect(PilotWidgetInspector.findElement('Home page'), isNull);
    });
  });
}
