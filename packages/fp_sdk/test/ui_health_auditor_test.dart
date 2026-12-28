import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  group('UiHealthAuditor', () {
    testWidgets(
      'a summary skips detailed findings but keeps the health counts',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Text('A small label', style: TextStyle(fontSize: 8)),
            ),
          ),
        );
        final full = UiHealthAuditor.audit();
        final summary = UiHealthAuditor.audit(summary: true);
        expect(full['textSizes'], isNotEmpty);
        expect(summary, isNot(contains('coveredControls')));
        expect(summary, isNot(contains('textSizes')));
        expect(
          summary,
          {...full}..removeWhere(
            (key, _) => const {
              'coveredControls',
              'fixedText',
              'textSizes',
            }.contains(key),
          ),
        );
      },
    );

    testWidgets('a snapshot supplies both the tap-size and clipping checks', (
      tester,
    ) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final report = UiHealthAuditor.audit(
        interactiveElements: [
          {
            'type': 'Button',
            'key': 'small',
            'bounds': {'x': -6, 'y': 10, 'width': 20, 'height': 20},
          },
        ],
      );
      expect(report['accessibilityIssueCount'], 1);
      expect(report['clippedElementCount'], 1);
      expect(UiHealthAuditor.audit()['accessibilityIssueCount'], 0);
      expect(UiHealthAuditor.detectClippedElements(), isEmpty);
    });

    testWidgets('reports an overflowing Row once, not once per wrapper', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 100,
              child: Row(children: [SizedBox(width: 300, height: 10)]),
            ),
          ),
        ),
      );
      tester.takeException(); // the overflow FlutterError itself

      final report = UiHealthAuditor.audit();
      expect(report['overflowCount'], 1);
      final overflow = (report['overflows'] as List).single as Map;
      expect(overflow['type'], 'Row');
      expect(overflow['pixels'], 200.0);
      expect(overflow['side'], 'right');
      expect(
        overflow['details'],
        contains('overflowed by 200.0px on the right'),
      );
    });

    testWidgets('flags each undersized control once', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: const SizedBox(width: 20, height: 20),
              ),
            ),
          ),
        ),
      );

      final report = UiHealthAuditor.audit();
      expect(report['accessibilityIssueCount'], 1);
      expect(report['overflowCount'], 0);
    });

    testWidgets('standard Material controls pass', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                ElevatedButton(onPressed: () {}, child: const Text('Save')),
                IconButton(onPressed: () {}, icon: const Icon(Icons.add)),
                const TextField(),
              ],
            ),
          ),
        ),
      );

      expect(UiHealthAuditor.audit()['isHealthy'], isTrue);
    });

    testWidgets('flags a vertical list with no room to show its content', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const SizedBox(height: 260),
                // Landscape-phone shape: the header ate the window.
                SizedBox(
                  height: 40,
                  child: ListView.builder(
                    itemCount: 20,
                    itemBuilder: (_, i) =>
                        SizedBox(height: 60, child: Text('$i')),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final report = UiHealthAuditor.audit();
      expect(report['crampedScrollableViewCount'], 1);
      final finding = (report['crampedScrollables'] as List).single as Map;
      expect('${finding['details']}', contains('shows 40 dp'));
      expect(report['isHealthy'], isFalse);
    });

    testWidgets('does not flag a list with room', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              itemCount: 20,
              itemBuilder: (_, i) => SizedBox(height: 60, child: Text('$i')),
            ),
          ),
        ),
      );

      expect(UiHealthAuditor.audit()['crampedScrollableViewCount'], 0);
    });

    testWidgets('does not flag a short list that nearly fits', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const SizedBox(height: 260),
                SizedBox(
                  height: 100,
                  child: ListView(
                    children: const [
                      SizedBox(height: 55),
                      SizedBox(height: 55),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(UiHealthAuditor.audit()['crampedScrollableViewCount'], 0);
    });

    testWidgets('flags a label cut by maxLines', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 60,
              child: Text(
                'Starting cash amount',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      );

      final report = UiHealthAuditor.audit();
      expect(report['clippedTextCount'], 1);
      expect(
        ((report['clippedText'] as List).single as Map)['text'],
        contains('Starting cash'),
      );
    });

    testWidgets(
      'flags an interactive element partially clipped by viewport edge',
      (tester) async {
        tester.view.physicalSize = const Size(400, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    top: 570,
                    left: 20,
                    child: ElevatedButton(
                      key: const Key('submit_btn'),
                      onPressed: () {},
                      child: const SizedBox(
                        width: 100,
                        height: 50,
                        child: Text('Submit'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final report = UiHealthAuditor.audit();
        expect(report['clippedElementCount'], 1);
        final clipped = (report['clippedElements'] as List).single as Map;
        expect(clipped['target'], 'submit_btn');
        expect(clipped['issue'], contains('clipped by viewport bottom edge'));
        expect(report['isHealthy'], isFalse);
      },
    );
    testWidgets('a list row cut off where the list scrolls is not flagged', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              itemCount: 50,
              itemExtent: 70, // 600 / 70: row 8 is half off the bottom
              itemBuilder: (context, i) => TextButton(
                key: Key('row_$i'),
                onPressed: () {},
                child: Text('Row $i'),
              ),
            ),
          ),
        ),
      );

      final report = UiHealthAuditor.audit();
      expect(report['clippedElementCount'], 0);
    });

    testWidgets('a button clipped inside a list row still is flagged', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                ListView(children: const [SizedBox(height: 100)]),
                Positioned(
                  top: 570,
                  left: 20,
                  child: ElevatedButton(
                    key: const Key('over_list'),
                    onPressed: () {},
                    child: const SizedBox(width: 100, height: 50),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final report = UiHealthAuditor.audit();
      expect(report['clippedElementCount'], 1);
    });

    testWidgets(
      'does not flag an element whose edge lands exactly on the viewport',
      (tester) async {
        // Matches the bottom navigation bar that reproduced this in the field:
        // y 640 + height 68 on a 708dp screen. That bar is fully on screen, but a
        // strict `y + h > height` comparison reported it as cut off by 0px.
        tester.view.physicalSize = const Size(320, 708);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    top: 640,
                    left: 0,
                    child: ElevatedButton(
                      key: const Key('nav_tab'),
                      onPressed: () {},
                      child: const SizedBox(
                        width: 64,
                        height: 68,
                        child: Text('Today'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final report = UiHealthAuditor.audit();
        expect(report['clippedElementCount'], 0);
        expect(report['isHealthy'], isTrue);
      },
    );

    testWidgets(
      'reports the real amount when an element is clipped horizontally',
      (tester) async {
        // Reaches the left-edge branch: an element pushed off the left reports
        // its overshoot rather than a hardcoded 0px. The top branch is checked
        // before the left one, so only x is out of range here.
        tester.view.physicalSize = const Size(400, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    top: 20,
                    left: -12,
                    child: ElevatedButton(
                      key: const Key('offscreen_btn'),
                      onPressed: () {},
                      child: const SizedBox(
                        width: 100,
                        height: 50,
                        child: Text('Submit'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final report = UiHealthAuditor.audit();
        final clipped = (report['clippedElements'] as List).single as Map;
        expect(clipped['issue'], contains('clipped by viewport left edge'));
        expect(clipped['issue'], contains('cut off by 12px'));
      },
    );
  });
}
