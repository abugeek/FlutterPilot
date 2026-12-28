import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/hit_test_utils.dart';
import 'package:fp_sdk/src/scroll_simulator.dart';
import 'package:fp_sdk/src/widget_inspector.dart';

/// Runs a search, pumping the frames it waits for (tests have no real ones).
Future<bool> search(
  WidgetTester tester,
  String target, {
  bool pages = false,
}) async {
  bool? found;
  // The traversal checks count builds. A busy host should not turn
  // them into benchmarks. Exercise the actual deadline separately.
  ScrollSimulator(
    timeLimit: const Duration(seconds: 30),
  ).search(target, pages: pages).then((v) => found = v);
  while (found == null) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  return found!;
}

Widget tile(String label) =>
    SizedBox(height: 56, child: Text(label, key: ValueKey(label)));

Widget app(Widget body) => MaterialApp(home: Scaffold(body: body));

Widget longList({double start = 0, bool reverse = false}) => ListView.builder(
  controller: ScrollController(initialScrollOffset: start),
  reverse: reverse,
  itemCount: 500,
  itemBuilder: (_, i) => tile('Item $i'),
);

bool onScreen(String text) {
  final e = PilotWidgetInspector.findElement(text, partial: false);
  return e != null && HitTestUtils.isElementHittable(e);
}

double offsetOf(WidgetTester tester) => tester
    .state<ScrollableState>(find.byType(Scrollable).first)
    .position
    .pixels;

void main() {
  testWidgets(
    'an incomplete scan reports the limit and forbids a partial tap',
    (tester) async {
      await tester.pumpWidget(app(longList(start: 22300)));
      final scan = ScrollSimulator(timeLimit: Duration.zero);
      expect(await scan.search('Item 3'), isFalse);
      expect(scan.report, contains('time limit'));
      expect(scan.allowPartial, isFalse);
      expect(offsetOf(tester), 22300);
    },
  );

  testWidgets(
    'a variable sliver is scanned linearly and a miss restores its offset',
    (tester) async {
      var builds = 0;
      await tester.pumpWidget(
        app(
          CustomScrollView(
            slivers: [
              const SliverAppBar(title: Text('Catalog')),
              SliverList.builder(
                itemCount: 500,
                itemBuilder: (_, i) {
                  builds++;
                  return SizedBox(
                    height: i.isEven ? 48 : 64,
                    child: tile('Row $i'),
                  );
                },
              ),
            ],
          ),
        ),
      );
      expect(await search(tester, 'Row 480'), isTrue);
      expect(onScreen('Row 480'), isTrue);
      expect(builds, lessThan(700));
      final start = offsetOf(tester);
      builds = 0;
      expect(await search(tester, 'Row 999'), isFalse);
      expect(builds, lessThan(1200));
      expect(offsetOf(tester), start);
      expect(onScreen('Row 480'), isTrue);
    },
  );

  testWidgets(
    'a miss preserves a scrolled carousel when the outer list recycles rows',
    (tester) async {
      await tester.pumpWidget(
        app(
          ListView(
            children: [
              const SizedBox(height: 1200),
              SizedBox(
                height: 90,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: 50,
                  itemBuilder: (_, i) =>
                      SizedBox(width: 100, child: tile('Row $i')),
                ),
              ),
              const SizedBox(height: 1300),
            ],
          ),
        ),
      );
      expect(await search(tester, 'Row 40'), isTrue);
      final start = offsetOf(tester);
      expect(await search(tester, 'absent'), isFalse);
      expect(offsetOf(tester), start);
      expect(onScreen('Row 40'), isTrue);
    },
  );

  testWidgets('a numeric key is only a hint and the exact row still wins', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        ListView.builder(
          itemCount: 100,
          itemBuilder: (_, i) => tile(i == 75 ? 'item3' : 'other$i'),
        ),
      ),
    );
    expect(await search(tester, 'item3'), isTrue);
    expect(onScreen('item3'), isTrue);
  });

  testWidgets('an unscrollable viewport still exposes a lazy list inside it', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        ListView(
          children: [
            SizedBox(
              height: 100,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: 500,
                itemBuilder: (_, i) =>
                    SizedBox(width: 100, child: tile('Row $i')),
              ),
            ),
          ],
        ),
      ),
    );
    expect(await search(tester, 'Row 480'), isTrue);
    expect(onScreen('Row 480'), isTrue);
    expect(await search(tester, 'Row 999'), isFalse);
    expect(onScreen('Row 480'), isTrue);
  });

  testWidgets('an item a lazy list has not built yet, further down', (
    tester,
  ) async {
    await tester.pumpWidget(app(longList()));
    expect(find.text('Item 420'), findsNothing);
    expect(await search(tester, 'Item 420'), isTrue);
    expect(onScreen('Item 420'), isTrue);
  });

  testWidgets('an item above where the list starts', (tester) async {
    await tester.pumpWidget(app(longList(start: 14000)));
    expect(await search(tester, 'Item 3'), isTrue);
    expect(onScreen('Item 3'), isTrue);
  });

  testWidgets('a reversed (chat) list', (tester) async {
    await tester.pumpWidget(app(longList(reverse: true)));
    expect(await search(tester, 'Item 300'), isTrue);
    expect(onScreen('Item 300'), isTrue);
  });

  testWidgets('a grid', (tester) async {
    await tester.pumpWidget(
      app(
        GridView.builder(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
          ),
          itemCount: 800,
          itemBuilder: (_, i) => tile('Cell $i'),
        ),
      ),
    );
    expect(await search(tester, 'Cell 777'), isTrue);
    expect(onScreen('Cell 777'), isTrue);
  });

  testWidgets('a card in a horizontal list inside a vertical one', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        ListView.builder(
          itemCount: 30,
          itemBuilder: (_, r) => SizedBox(
            height: 60,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: 50,
              itemBuilder: (_, c) =>
                  SizedBox(width: 140, child: tile('Card $r-$c')),
            ),
          ),
        ),
      ),
    );
    expect(await search(tester, 'Card 20-40'), isTrue);
    expect(onScreen('Card 20-40'), isTrue);
  });

  testWidgets('"Item 3" is not satisfied by "Item 399" on the way', (
    tester,
  ) async {
    await tester.pumpWidget(app(longList(start: 22300)));
    // Only "Item 399" contains "Item 3" on this screen.
    expect(PilotWidgetInspector.findElement('Item 3'), isNotNull);
    expect(PilotWidgetInspector.lastMatchPartial, isTrue);
    expect(PilotWidgetInspector.findElement('Item 3', partial: false), isNull);

    expect(await search(tester, 'Item 3'), isTrue);
    expect(onScreen('Item 3'), isTrue);
    expect(PilotWidgetInspector.findElement('Item 3'), isNotNull);
    expect(PilotWidgetInspector.lastMatchPartial, isFalse);
  });

  testWidgets('with the window hidden (frames off), without a frame', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        ListView.builder(
          itemCount: 30,
          itemBuilder: (_, r) => SizedBox(
            height: 60,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: 50,
              itemBuilder: (_, c) =>
                  SizedBox(width: 140, child: tile('Card $r-$c')),
            ),
          ),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(tester.binding.framesEnabled, isFalse);

    // No pumping: the search builds and lays out by itself.
    expect(
      await ScrollSimulator(
        timeLimit: const Duration(seconds: 30),
      ).search('Card 20-40'),
      isTrue,
    );
    expect(onScreen('Card 20-40'), isTrue);
    expect(tester.takeException(), isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('turns the pages of a PageView only when asked to', (
    tester,
  ) async {
    final turned = <int>[];
    await tester.pumpWidget(
      app(
        PageView(
          onPageChanged: turned.add,
          children: [longList(), const Text('Second'), const Text('Third')],
        ),
      ),
    );
    expect(await search(tester, 'Third'), isFalse);
    expect(await search(tester, 'Item 90'), isTrue, reason: 'on this page');
    expect(turned, isEmpty);
    expect(await search(tester, 'Third', pages: true), isTrue);
    expect(turned, contains(2));
  });

  testWidgets('does not page through a view that is built whole', (
    tester,
  ) async {
    var scrolls = 0;
    Widget long(List<Widget> top) => app(
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (_) {
          scrolls++;
          return false;
        },
        child: SingleChildScrollView(
          child: Column(
            children: [...top, for (var i = 0; i < 400; i++) tile('Row $i')],
          ),
        ),
      ),
    );
    await tester.pumpWidget(long(const []));
    expect(await search(tester, 'Row 390'), isTrue);
    expect(onScreen('Row 390'), isTrue);
    await tester.pumpWidget(Container());
    await tester.pumpWidget(long(const []));
    scrolls = 0;
    expect(await search(tester, 'Nothing'), isFalse);
    expect(scrolls, lessThan(5));
    expect(offsetOf(tester), 0);

    // A lazy row of cards inside it is still searched.
    await tester.pumpWidget(Container());
    await tester.pumpWidget(
      long([
        SizedBox(
          height: 60,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: 60,
            itemBuilder: (_, i) => SizedBox(width: 200, child: Text('Card $i')),
          ),
        ),
      ]),
    );
    expect(await search(tester, 'Card 50'), isTrue);
    expect(onScreen('Card 50'), isTrue);
  });

  testWidgets('a missing item leaves the list where it was', (tester) async {
    await tester.pumpWidget(app(longList(start: 5000)));
    expect(await search(tester, 'Item 9999'), isFalse);
    expect(offsetOf(tester), 5000);
  });
}
