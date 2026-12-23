import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/widget_inspector.dart';

void main() {
  group('PilotWidgetInspector', () {
    testWidgets(
      'text assertions include live visible values and exclude secrets, keys and hidden tabs',
      (tester) async {
        final value = TextEditingController(text: '1.5');
        final password = TextEditingController(text: 'hidden-secret');
        addTearDown(value.dispose);
        addTearDown(password.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  TextField(key: const Key('keyOnly'), controller: value),
                  TextField(controller: password, obscureText: true),
                  const SelectableText('rgb(51, 102, 153)'),
                  const Text.rich(TextSpan(text: 'Distance')),
                  IndexedStack(
                    index: 0,
                    children: [
                      const Text('Here'),
                      TextFormField(initialValue: 'another tab'),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        bool has(String text, {bool exact = true}) =>
            PilotWidgetInspector.hasVisibleText(text, exact: exact);
        expect(has('1.5'), isTrue);
        expect(has('1.'), isFalse);
        expect(has('1.', exact: false), isTrue);
        expect(has('hidden-secret'), isFalse);
        expect(has('hidden', exact: false), isFalse);
        expect(has('keyOnly'), isFalse);
        expect(has('another tab'), isFalse);
        expect(has('rgb(51, 102, 153)'), isTrue);
        expect(has('Distance'), isTrue);
        expect(has('Here'), isTrue);
        value.text = '4.5';
        await tester.pump();
        expect(has('1.5'), isFalse);
        expect(has('4.5'), isTrue);
      },
    );

    testWidgets(
      'custom checkbox inside a tappable card wins by label or row key',
      (tester) async {
        var cardTaps = 0;
        var checkTaps = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  GestureDetector(
                    key: const Key('paper'),
                    onTap: () => cardTaps++,
                    child: Row(
                      children: [
                        const Text('Renew library card'),
                        Semantics(
                          button: true,
                          checked: false,
                          excludeSemantics: true,
                          label: 'Mark Renew library card as done',
                          child: GestureDetector(
                            onTap: () => checkTaps++,
                            behavior: HitTestBehavior.opaque,
                            child: const SizedBox.square(dimension: 26),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    key: const Key('many'),
                    children: [
                      Checkbox(
                        key: const Key('check'),
                        value: false,
                        onChanged: (_) {},
                      ),
                      Switch(value: true, onChanged: (_) {}),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        Element? toggle(String key) => PilotWidgetInspector.toggleUnder(
          PilotWidgetInspector.findElement(key)!,
        );
        final named = PilotWidgetInspector.findElement(
          'Mark Renew library card as done',
        )!;
        expect(named.widget, isA<Semantics>());
        expect(toggle('paper'), same(named));
        expect(PilotWidgetInspector.controlValue(named), isFalse);
        await tester.tap(find.byWidget(named.widget));
        expect(checkTaps, 1);
        expect(cardTaps, 0);
        expect(toggle('many'), isNull);
        expect(toggle('check')!.widget, isA<Checkbox>());
      },
    );

    testWidgets('captures widget tree', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Text('Hello'),
                ElevatedButton(
                  key: const Key('submit_button'),
                  onPressed: () {},
                  child: const Text('Submit'),
                ),
              ],
            ),
          ),
        ),
      );

      final tree = PilotWidgetInspector.captureWidgetTree();

      expect(tree, isNotNull);
      // In a test environment, the root might be RootWidget or View
      expect(tree.toString(), contains('MaterialApp'));

      // Verify button exists in tree
      String treeString = tree.toString();
      expect(treeString, contains('ElevatedButton'));
      expect(treeString, contains('submit_button'));
    });

    testWidgets('tree keys are shown as written, without [<\'…\'>]', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              ElevatedButton(
                key: const Key('submit_button'),
                onPressed: () {},
                child: const Text('Submit'),
              ),
              const KeyedSubtree(key: ValueKey(1), child: Text('Slot')),
            ],
          ),
        ),
      );
      final keys = <Object?>[];
      void visit(Map<String, dynamic> n) {
        if (n['key'] != null) keys.add(n['key']);
        for (final c in (n['children'] as List?) ?? const []) {
          visit(c as Map<String, dynamic>);
        }
      }

      visit(PilotWidgetInspector.captureWidgetTree());
      expect(keys, ['submit_button', '1']);
    });

    test('get_widget_tree output: rects, parent-sized ones and Text '
        'selectors left out', () {
      final out = PilotWidgetInspector.treeForOutput({
        'type': 'Scaffold',
        'layout': {'x': 0, 'y': 0, 'w': 800, 'h': 600},
        'children': [
          {
            'type': 'Padding',
            'layout': {'x': 0, 'y': 0, 'w': 800, 'h': 600},
            'children': [
              {
                'type': 'IconButton',
                'selector': "IconButton['Save']",
                'layout': {'x': 10, 'y': 20, 'w': 40, 'h': 40},
              },
              {'type': 'Text', 'selector': "Text['Hi']", 'text': 'Hi'},
            ],
          },
        ],
      });
      expect(out, {
        'type': 'Scaffold',
        'rect': [0, 0, 800, 600],
        'children': [
          {
            'type': 'Padding',
            'children': [
              {
                'type': 'IconButton',
                'selector': "IconButton['Save']",
                'rect': [10, 20, 40, 40],
              },
              {'type': 'Text', 'text': 'Hi'},
            ],
          },
        ],
      });
    });

    testWidgets('a toggled switch shows up in the tree diff', (tester) async {
      Future<Map<String, dynamic>> treeWith(bool on) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SwitchListTile(
                key: const ValueKey('dark'),
                title: const Text('Dark mode'),
                value: on,
                onChanged: (_) {},
              ),
            ),
          ),
        );
        return PilotWidgetInspector.captureWidgetTree();
      }

      final off = await treeWith(false);
      final on = await treeWith(true);
      final diff = PilotWidgetInspector.diffWidgetTrees(off, on);
      expect(diff['modifiedCount'], 1);
      expect(diff['modified'].toString(), contains('= false'));
      expect(diff['modified'].toString(), contains('= true'));
    });

    testWidgets('findElementByKey finds widget', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Container(
              key: const Key('my_container'),
              child: const Text('Test'),
            ),
          ),
        ),
      );

      final element = PilotWidgetInspector.findElementByKey('my_container');

      expect(element, isNotNull);
      expect(element!.widget, isA<Container>());
    });

    testWidgets("a Type['key'] selector finds a widget by its key", (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const TextField(
                  key: Key('my_key'),
                  decoration: InputDecoration(hintText: 'Something else'),
                ),
                CheckboxListTile(
                  key: const Key('accept_terms'),
                  value: false,
                  onChanged: (_) {},
                  title: const Text('Accept the terms'),
                ),
              ],
            ),
          ),
        ),
      );

      // The key wins even though the field's hint is worded differently.
      final field = PilotWidgetInspector.findElement("TextField['my_key']");
      expect(field, isNotNull);
      expect(field!.widget, isA<TextField>());
      expect((field.widget as TextField).key, const Key('my_key'));

      // The list tile carries the key; the value names the tile, not the
      // control it builds.
      final tile = PilotWidgetInspector.findElement("Checkbox['accept_terms']");
      expect(tile, isNotNull);
      expect(tile!.widget, isA<CheckboxListTile>());
      expect((tile.widget as CheckboxListTile).key, const Key('accept_terms'));

      // A key that is not in the tree still resolves to nothing.
      expect(PilotWidgetInspector.findElement("TextField['missing']"), isNull);
    });

    testWidgets('countElements counts correctly', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(children: [Text('1'), Text('2')]),
        ),
      );

      final root = tester.element(find.byType(Column));
      final count = PilotWidgetInspector.countElements(root);

      // Column + 2 Text widgets + their internal children (RichText, etc.)
      expect(count, greaterThanOrEqualTo(3));
    });
  });

  group('interactive elements skip framework noise', () {
    Widget scaffoldApp() => MaterialApp(
      home: DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Home'),
            actions: [
              PopupMenuButton<int>(
                tooltip: 'Menu',
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 1, child: Text('A')),
                ],
              ),
            ],
            bottom: const TabBar(
              tabs: [
                Tab(text: 'One'),
                Tab(text: 'Two'),
              ],
            ),
          ),
          drawer: Drawer(
            child: ListView(
              children: [
                const Text('In drawer'),
                ListTile(title: const Text('Drawer item'), onTap: () {}),
              ],
            ),
          ),
          body: TabBarView(
            children: [
              Column(
                children: [
                  ElevatedButton(onPressed: () {}, child: const Text('Go')),
                  KeyedSubtree(
                    key: const ValueKey(_Slot.body),
                    child: TextButton(
                      key: const GlobalObjectKey(7),
                      onPressed: () {},
                      child: const Text('Push Later'),
                    ),
                  ),
                ],
              ),
              const Text('second'),
            ],
          ),
        ),
      ),
    );

    List<String?> labels() => [
      for (final e in PilotWidgetInspector.getInteractiveElements())
        e['text'] as String?,
    ];

    testWidgets('app bar, tab bar and scaffold are not merged entries', (
      tester,
    ) async {
      await tester.pumpWidget(scaffoldApp());
      expect(labels(), [
        'Go',
        'Push Later',
        'Open navigation menu',
        'Menu',
        'One',
        'Two',
      ]);
      final types = PilotWidgetInspector.getInteractiveElements().map(
        (e) => e['type'],
      );
      expect(types, isNot(contains('Scaffold')));
      expect(types, isNot(contains('AppBar')));
      expect(types, isNot(contains('TabBar')));
      expect(types, containsAll(['ElevatedButton', 'PopupMenuButton<int>']));
    });

    testWidgets('open drawer lists its items, not the scrim', (tester) async {
      await tester.pumpWidget(scaffoldApp());
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      expect(labels(), ['Drawer item']);
    });

    testWidgets('not-found hints leave out framework and private keys', (
      tester,
    ) async {
      await tester.pumpWidget(scaffoldApp());
      final hints = PilotWidgetInspector.getAvailableActionableTargets(
        limit: 50,
      );
      expect(hints.take(3), ['Go', 'Push Later', 'Open navigation menu']);
      for (final noise in [
        'GlobalObjectKey',
        '_ScaffoldSlot',
        '_Slot',
        'StandardComponentType',
        '[<',
      ]) {
        expect(hints.where((h) => h.contains(noise)), isEmpty, reason: noise);
      }
    });

    testWidgets('hints still include keys the app wrote', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Card(
              key: const ValueKey('login_card'),
              child: ElevatedButton(
                key: const ValueKey(3),
                onPressed: () {},
                child: const Text('Log In'),
              ),
            ),
          ),
        ),
      );
      expect(PilotWidgetInspector.getAvailableActionableTargets(), [
        '3',
        'login_card',
      ]);
    });

    testWidgets('a tappable container is labelled by its own text only', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                InkWell(
                  onTap: () {},
                  child: Row(
                    children: [
                      TextButton(onPressed: () {}, child: const Text('A')),
                      TextButton(onPressed: () {}, child: const Text('B')),
                    ],
                  ),
                ),
                InkWell(
                  onTap: () {},
                  child: Row(
                    children: [
                      const Text('Title'),
                      IconButton(
                        tooltip: 'Delete',
                        onPressed: () {},
                        icon: const Icon(Icons.delete),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      expect(labels(), ['A', 'B', 'Title', 'Delete']);
    });

    test('calculateSimilarity computes bigram Dice coefficient accurately', () {
      expect(PilotWidgetInspector.calculateSimilarity('submit', 'submit'), 1.0);
      expect(
        PilotWidgetInspector.calculateSimilarity('submt', 'submit'),
        greaterThanOrEqualTo(0.6),
      );
      expect(
        PilotWidgetInspector.calculateSimilarity('save', 'cancel'),
        lessThan(0.3),
      );
    });
  });
}

enum _Slot { body }
