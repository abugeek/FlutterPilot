import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

/// What the inspector costs the app per action on a busy screen: every action
/// reports what is tappable afterwards, so this runs on the app's UI isolate
/// once per tap or swipe. A product grid of 200 cards is a realistic POS
/// screen. Prints medians so a change can be compared; asserts only a loose
/// ceiling, since machines differ.
void main() {
  Widget card(int i) => Card(
    child: InkWell(
      onTap: () {},
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(Icons.inventory_2),
                const Spacer(),
                ValueListenableBuilder<int>(
                  valueListenable: ValueNotifier<int>(i),
                  builder: (_, v, _) => Text('$v'),
                ),
              ],
            ),
            Text('Product ${i.toString().padLeft(5, '0')}'),
            Tooltip(message: 'Price', child: Text('${i * 500} so\'m')),
          ],
        ),
      ),
    ),
  );

  Future<void> pumpGrid(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 20000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Wrap(children: [for (var i = 0; i < 200; i++) card(i)]),
          ),
        ),
      ),
    );
  }

  double medianMs(void Function() body, {int runs = 15}) {
    body(); // warm-up
    final times = <int>[];
    for (var i = 0; i < runs; i++) {
      final sw = Stopwatch()..start();
      body();
      times.add(sw.elapsedMicroseconds);
    }
    times.sort();
    return times[times.length ~/ 2] / 1000;
  }

  testWidgets('interactive elements on a 200-card grid', (tester) async {
    await pumpGrid(tester);
    late int count;
    final ms = medianMs(
      () => count = PilotWidgetInspector.getInteractiveElements().length,
    );
    // ignore: avoid_print
    print(
      'getInteractiveElements: ${ms.toStringAsFixed(2)} ms ($count elements)',
    );
    expect(count, greaterThanOrEqualTo(200));
    expect(ms, lessThan(2000));
  });

  testWidgets('find by visible text on a 200-card grid', (tester) async {
    await pumpGrid(tester);
    final ms = medianMs(() {
      expect(PilotWidgetInspector.findElement('Product 00199'), isNotNull);
    });
    // ignore: avoid_print
    print('findElement(text): ${ms.toStringAsFixed(2)} ms');
    expect(ms, lessThan(2000));
  });

  testWidgets('full app snapshot on a 200-card grid', (tester) async {
    await pumpGrid(tester);
    late Map<String, dynamic> snapshot;
    final ms = medianMs(() => snapshot = FlutterPilot.getAppSnapshot());
    // ignore: avoid_print
    print('getAppSnapshot: ${ms.toStringAsFixed(2)} ms');
    expect(
      (snapshot['interactiveElements'] as List).length,
      greaterThanOrEqualTo(200),
    );
    expect(snapshot['health'], contains('accessibilityIssueCount'));
    expect(ms, lessThan(2000));
  });
}
