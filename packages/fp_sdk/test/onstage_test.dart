import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/onstage.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

void main() {
  List<String> onstage() {
    final texts = <String>[];
    void visit(Element e) {
      if (e.widget case Text(:final data?)) texts.add(data);
      e.visitOnstageChildren(visit);
    }

    WidgetsBinding.instance.rootElement!.visitOnstageChildren(visit);
    return texts;
  }

  testWidgets('a list without a layout is skipped, the rest is seen', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            const Text('above'),
            Column(
              children: [
                ListView(children: const [Text('in list')]),
              ],
            ),
            const Text('below'),
            const Center(child: Padding(padding: EdgeInsets.zero)),
          ],
        ),
      ),
    );
    // Flutter reports the layout error (and its consequences) itself.
    while (tester.takeException() != null) {}
    expect(onstage(), ['above', 'below']);
    final audit = UiHealthAuditor.audit();
    expect(audit['isHealthy'], isFalse);
    expect((audit['layoutFailed'] as List).single['type'], 'ListView');
  });

  testWidgets('controls on a screen whose layout failed can be audited', (
    tester,
  ) async {
    Widget button(double left) => Positioned(
      left: left,
      child: ElevatedButton(onPressed: () {}, child: const Text('Overlaps')),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            button(0),
            button(30),
            Column(
              children: [
                ElevatedButton(onPressed: () {}, child: const Text('Broken')),
                ListView(children: const [Text('in list')]),
              ],
            ),
          ],
        ),
      ),
    );
    while (tester.takeException() != null) {}
    expect(UiHealthAuditor.audit()['coveredControls'], isA<List>());
  });

  testWidgets('rows scrolled out of view stay left out', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ListView(
          children: [
            for (var i = 0; i < 50; i++)
              SizedBox(height: 100, child: Text('$i')),
          ],
        ),
      ),
    );
    expect(onstage(), ['0', '1', '2', '3', '4', '5']);
    expect(UiHealthAuditor.audit()['layoutFailed'], isEmpty);
  });

  testWidgets('an error from the visitor is not swallowed', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: ListView(children: const [Text('x')])),
    );
    final viewport = tester.element(find.byType(Viewport));
    expect(
      () => viewport.visitOnstageChildren((_) => throw StateError('mine')),
      throwsStateError,
    );
  });
}
