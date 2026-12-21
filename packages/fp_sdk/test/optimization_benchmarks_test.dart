import 'dart:convert';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  group('Optimization & Performance Benchmarks', () {
    testWidgets(
      'Single-Pass O(N) Matcher accurately finds multi-priority targets',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              appBar: AppBar(title: const Text('Store')),
              body: Center(
                child: Column(
                  children: [
                    const Text('Welcome Back!'),
                    ElevatedButton(
                      key: const ValueKey('checkout_btn'),
                      onPressed: () {},
                      child: const Text('Proceed to Checkout'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // Key lookup (Priority 100)
        final keyElem = PilotWidgetInspector.findElement('checkout_btn');
        expect(keyElem, isNotNull);

        // Cached lookup (O(1))
        final cachedElem = PilotWidgetInspector.findElement('checkout_btn');
        expect(cachedElem, equals(keyElem));

        // Semantic selector (Priority 90)
        final selectorElem = PilotWidgetInspector.findElement(
          "ElevatedButton['Proceed to Checkout']",
        );
        expect(selectorElem, isNotNull);

        // Button text (Priority 80)
        final textElem = PilotWidgetInspector.findElement(
          'Proceed to Checkout',
        );
        expect(textElem, isNotNull);
      },
    );

    testWidgets(
      'Semantic Tree Compaction significantly reduces JSON payload size',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: SizedBox(
                    width: 200,
                    height: 200,
                    child: DecoratedBox(
                      decoration: const BoxDecoration(color: Colors.blue),
                      child: Center(
                        child: ElevatedButton(
                          onPressed: () {},
                          child: const Text('Action'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        final rawTree = PilotWidgetInspector.captureWidgetTree(compact: false);
        final compactTree = PilotWidgetInspector.captureWidgetTree(
          compact: true,
        );

        final rawJson = json.encode(rawTree);
        final compactJson = json.encode(compactTree);

        // Compact version should be significantly smaller in byte/token size
        expect(compactJson.length, lessThan(rawJson.length));

        // But still contains the actionable button and text
        expect(compactJson, contains('Action'));
      },
    );

    test(
      'Fast similarity pre-filter handles length differences without GC pressure',
      () {
        final simExact = PilotWidgetInspector.calculateSimilarity(
          'login',
          'login',
        );
        expect(simExact, equals(1.0));

        final simClose = PilotWidgetInspector.calculateSimilarity(
          'create account',
          'create new account',
        );
        expect(simClose, greaterThan(0.65));

        final simFar = PilotWidgetInspector.calculateSimilarity(
          'a',
          'this is a completely different long string',
        );
        expect(simFar, equals(0.0));
      },
    );

    testWidgets(
      'Scoped subtree capture extracts only targeted dialog/container',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const Text('Header Background'),
                  Container(
                    key: const ValueKey('scoped_form'),
                    child: Column(
                      children: [
                        const Text('Form Field 1'),
                        ElevatedButton(
                          onPressed: () {},
                          child: const Text('Submit Form'),
                        ),
                      ],
                    ),
                  ),
                  const Text('Footer Background'),
                ],
              ),
            ),
          ),
        );

        final fullTree = PilotWidgetInspector.captureWidgetTree();
        final scopedTree = PilotWidgetInspector.captureWidgetTree(
          rootQuery: 'scoped_form',
        );

        final fullJson = json.encode(fullTree);
        final scopedJson = json.encode(scopedTree);

        expect(scopedJson.length, lessThan(fullJson.length));
        expect(scopedJson, contains('Submit Form'));
        expect(scopedJson, isNot(contains('Header Background')));
      },
    );

    test('diffWidgetTrees calculates delta between two states accurately', () {
      final tree1 = {
        'type': 'Column',
        'children': [
          {'type': 'Text', 'text': 'Welcome User'},
          {'type': 'ElevatedButton', 'key': 'login_btn', 'text': 'Login'},
        ],
      };

      final tree2 = {
        'type': 'Column',
        'children': [
          {'type': 'Text', 'text': 'Welcome Alice!'},
          {'type': 'ElevatedButton', 'key': 'logout_btn', 'text': 'Logout'},
          {'type': 'Text', 'key': 'badge', 'text': 'Pro Member'},
        ],
      };

      final diff = PilotWidgetInspector.diffWidgetTrees(tree1, tree2);
      expect(diff['hasChanges'], isTrue);
      expect(diff['added'], contains(contains('badge')));
      expect(diff['removed'], contains(contains('login_btn')));
    });

    test('diffWidgetTrees preserves duplicate keys at different paths', () {
      final tree = {
        'type': 'Column',
        'children': [
          {'type': 'Text', 'key': 'row', 'text': 'first'},
          {'type': 'Text', 'key': 'row', 'text': 'second'},
        ],
      };
      final changed = {
        'type': 'Column',
        'children': [
          {'type': 'Text', 'key': 'row', 'text': 'updated first'},
          {'type': 'Text', 'key': 'row', 'text': 'second'},
        ],
      };

      final diff = PilotWidgetInspector.diffWidgetTrees(tree, changed);
      expect(diff['modifiedCount'], 1);
      expect(diff['modified'], contains(contains('updated first')));
    });

    test(
      'diffWidgetTrees detects layout movements and bounding box shifts',
      () {
        final before = {
          'type': 'ListView',
          'children': [
            {
              'type': 'Card',
              'key': 'item_0',
              'layout': {'x': 0, 'y': 100, 'w': 300, 'h': 60},
            },
            {
              'type': 'Card',
              'key': 'item_1',
              'layout': {'x': 0, 'y': 170, 'w': 300, 'h': 60},
            },
          ],
        };
        final after = {
          'type': 'ListView',
          'children': [
            {
              'type': 'Card',
              'key': 'item_0',
              'layout': {'x': 0, 'y': 50, 'w': 300, 'h': 60},
            },
            {
              'type': 'Card',
              'key': 'item_1',
              'layout': {'x': 0, 'y': 120, 'w': 300, 'h': 60},
            },
          ],
        };

        final diff = PilotWidgetInspector.diffWidgetTrees(before, after);
        expect(diff['hasChanges'], isTrue);
        expect(diff['movedCount'], 2);
        expect(diff['moved'], contains(contains('dy: -50px')));
      },
    );

    testWidgets(
      'findElement matches chained (Parent -> Child) and positional selectors',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  Card(
                    key: const ValueKey('card_a'),
                    child: ElevatedButton(
                      onPressed: () {},
                      child: const Text('Action Button'),
                    ),
                  ),
                  Card(
                    key: const ValueKey('card_b'),
                    child: ElevatedButton(
                      onPressed: () {},
                      child: const Text('Action Button'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        // Chained lookup inside card_b specifically
        final chainedEl = PilotWidgetInspector.findElement(
          'card_b -> Button[\'Action Button\']',
        );
        expect(chainedEl, isNotNull);

        // Positional lookup: 2nd Action Button
        final positionalEl = PilotWidgetInspector.findElement(
          'Button[\'Action Button\'][index=1]',
        );
        expect(positionalEl, isNotNull);
      },
    );
  });
}
