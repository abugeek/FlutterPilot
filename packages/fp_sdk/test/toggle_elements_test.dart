import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

/// Field test (a settings screen): a Switch inside a settings row was listed as
/// a bare "GestureDetector" with no label or value.
void main() {
  Future<List<Map<String, dynamic>>> elements(
    WidgetTester tester,
    Widget body,
  ) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
    return PilotWidgetInspector.getInteractiveElements();
  }

  testWidgets('a switch in a row is named, labeled and has its state', (
    tester,
  ) async {
    final list = await elements(
      tester,
      Row(
        children: [
          const Expanded(child: Text('Keep screen on')),
          Switch(value: false, onChanged: (_) {}),
        ],
      ),
    );
    final toggle = list.singleWhere((e) => e['type'] == 'Switch');
    expect(toggle['state'], 'off');
    expect(toggle['text'], 'Keep screen on');
    expect(list.any((e) => e['type'] == 'GestureDetector'), isFalse);
  });

  testWidgets('checkbox values read as people say them', (tester) async {
    final list = await elements(
      tester,
      Column(
        children: [
          Checkbox(value: true, onChanged: (_) {}),
          Checkbox(value: null, tristate: true, onChanged: (_) {}),
        ],
      ),
    );
    final states = [
      for (final e in list)
        if (e['type'] == 'Checkbox') e['state'],
    ];
    expect(states, ['checked', 'mixed']);
  });

  testWidgets('a summary re-reads toggle state after a rebuild', (
    tester,
  ) async {
    for (final checked in [false, true, false]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Checkbox(value: checked, onChanged: (_) {}),
          ),
        ),
      );
      final snapshot = FlutterPilot.getAppSnapshot();
      final controls = snapshot['interactiveElements'] as List;
      final toggle = controls.singleWhere((e) => e['type'] == 'Checkbox');
      expect(toggle['state'], checked ? 'checked' : 'unchecked');
    }
  });

  // An app's AppButton: Semantics(label, excludeSemantics) around the real
  // button, showing a spinner instead of its text while busy.
  testWidgets('a busy button keeps the label of its Semantics wrapper', (
    tester,
  ) async {
    final list = await elements(
      tester,
      Semantics(
        label: 'Confirm sale',
        button: true,
        excludeSemantics: true,
        child: FilledButton(
          onPressed: () {},
          child: const SizedBox(width: 16, height: 16),
        ),
      ),
    );
    expect(list.single['text'], 'Confirm sale');
  });

  testWidgets('a labeled button carries no state', (tester) async {
    final list = await elements(
      tester,
      ElevatedButton(onPressed: () {}, child: const Text('Pay')),
    );
    expect(list.single['text'], 'Pay');
    expect(list.single.containsKey('state'), isFalse);
  });

  // An app's AppSwitch: Semantics(toggled) -> FocusableActionDetector ->
  // GestureDetector inside a settings row.
  testWidgets(
    'a custom switch with Semantics(toggled) is named, labeled, and carries state',
    (tester) async {
      final list = await elements(
        tester,
        Row(
          children: [
            const Expanded(child: Text('Keep screen on')),
            Semantics(
              toggled: false,
              child: FocusableActionDetector(
                child: Builder(
                  builder: (_) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    child: const SizedBox(width: 52, height: 32),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      final toggle = list.singleWhere((e) => e['type'] == 'Switch');
      expect(toggle['state'], 'off');
      expect(toggle['text'], 'Keep screen on');
      expect(list.any((e) => e['type'] == 'GestureDetector'), isFalse);
    },
  );

  testWidgets(
    'a busy button keeps its Semantics wrapper label across animation wrappers',
    (tester) async {
      final list = await elements(
        tester,
        Semantics(
          label: 'Confirm sale',
          button: true,
          excludeSemantics: true,
          child: Listener(
            child: AnimatedScale(
              scale: 1,
              duration: const Duration(milliseconds: 100),
              child: FilledButton(
                onPressed: () {},
                child: const SizedBox(width: 16, height: 16),
              ),
            ),
          ),
        ),
      );
      expect(list.single['text'], 'Confirm sale');
    },
  );
}
