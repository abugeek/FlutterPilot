import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

List<Map> covered() =>
    (UiHealthAuditor.audit()['coveredControls'] as List).cast<Map>();

void main() {
  Widget page(Widget body, {Widget? fab, Widget? drawer}) => MaterialApp(
    home: Scaffold(body: body, floatingActionButton: fab, drawer: drawer),
  );
  Widget button(String text) =>
      FilledButton(onPressed: () {}, child: Text(text));
  Widget at(double left, double top, Widget child) =>
      Positioned(left: left, top: top, child: child);

  group('controls under another control', () {
    testWidgets('names both when one takes the taps of the other', (t) async {
      await t.pumpWidget(
        page(
          Stack(
            children: [
              at(100, 100, SizedBox(width: 200, child: button('Publish'))),
              at(
                170,
                96,
                FloatingActionButton(onPressed: () {}, child: const Text('+')),
              ),
            ],
          ),
        ),
      );
      expect(covered().single, containsPair('target', 'Publish'));
      expect(covered().single, containsPair('coveredBy', '+'));
      expect(covered().single['source'], contains('audit_findings_test.dart'));
    });

    testWidgets('a small button on a card is the design', (t) async {
      await t.pumpWidget(
        page(
          Stack(
            children: [
              at(
                0,
                100,
                InkWell(
                  onTap: () {},
                  child: const SizedBox(
                    width: 400,
                    height: 120,
                    child: Text('Card'),
                  ),
                ),
              ),
              at(
                340,
                110,
                IconButton(onPressed: () {}, icon: const Icon(Icons.close)),
              ),
            ],
          ),
        ),
      );
      expect(covered(), isEmpty);
    });

    testWidgets('rows a list scrolls out from under the button are fine', (
      t,
    ) async {
      await t.pumpWidget(
        page(
          ListView(
            children: [
              for (var i = 0; i < 40; i++)
                Align(
                  alignment: Alignment.centerRight,
                  child: button('Row $i'),
                ),
            ],
          ),
          fab: FloatingActionButton(onPressed: () {}, child: const Text('+')),
        ),
      );
      expect(covered(), isEmpty);
    });

    testWidgets('a page under an open drawer or menu is not covered', (
      t,
    ) async {
      await t.pumpWidget(
        page(
          Column(
            children: [
              const SizedBox(height: 60),
              PopupMenuButton<int>(
                itemBuilder: (_) => [
                  for (var i = 0; i < 6; i++)
                    PopupMenuItem(value: i, child: Text('Item $i')),
                ],
                child: const Text('Menu'),
              ),
              for (var i = 0; i < 5; i++) button('Button $i'),
            ],
          ),
          drawer: Drawer(
            child: Column(
              children: [
                for (var i = 0; i < 8; i++)
                  ListTile(title: Text('Tile $i'), onTap: () {}),
              ],
            ),
          ),
        ),
      );
      await t.tap(find.text('Menu'));
      await t.pumpAndSettle();
      expect(find.text('Item 3'), findsOneWidget);
      expect(covered(), isEmpty);
      await t.tap(find.text('Item 3'));
      await t.pumpAndSettle();
      t.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await t.pumpAndSettle();
      expect(covered(), isEmpty);
    });
  });

  testWidgets('text that keeps its size at a larger text setting', (t) async {
    Future<List> fixed(double scale) async {
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const Scaffold(
            body: Column(
              children: [
                Text('Grows'),
                Text('Fixed', textScaler: TextScaler.noScaling),
                Icon(Icons.add),
              ],
            ),
          ),
        ),
      );
      return UiHealthAuditor.audit()['fixedText'] as List;
    }

    expect(await fixed(1), isEmpty);
    expect((await fixed(2)).single, containsPair('text', 'Fixed'));
  });

  testWidgets('a color used once is listed before one used often', (t) async {
    const often = Color(0xff224466), once = Color(0xffff00aa);
    await t.pumpWidget(
      page(
        Column(
          children: [
            for (var i = 0; i < 20; i++) Container(height: 4, color: often),
            const Text('Slip', style: TextStyle(color: once)),
          ],
        ),
      ),
    );
    final result = UiHealthAuditor.audit(designQuality: true);
    final colors = (result['unthemedColors'] as List).cast<Map>();
    expect(result['unthemedColorCount'], 21);
    expect(colors, hasLength(15));
    expect(colors[0]['color'], '#FFFF00AA');
    expect(colors[0]['count'], 1);
    expect(colors[1]['count'], 20);
    expect(colors[2].containsKey('count'), isFalse);
  });
}
