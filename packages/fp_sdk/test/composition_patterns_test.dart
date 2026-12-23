import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide TextFormField;
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

// A third-party library can define its own field without inheriting
// Flutter's material.TextFormField.
class TextFormField extends StatelessWidget {
  const TextFormField({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

class LibraryButton extends StatelessWidget {
  const LibraryButton({super.key, this.onPressed});
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onPressed != null,
    child: GestureDetector(
      onTap: onPressed,
      behavior: HitTestBehavior.opaque,
      child: const SizedBox.square(dimension: 48),
    ),
  );
}

const _a = ValueKey('a');
const _b = ValueKey('b');

Map _audit(String check) {
  final result = UiHealthAuditor.audit(
    designQuality: true,
    designSpec: {
      'composition': [
        {
          'check': check,
          'keys': check == 'primaryAction' ? ['a'] : ['a', 'b'],
        },
      ],
    },
  );
  return (result['composition'] as List).single;
}

Widget _page(Widget child, {TextDirection direction = TextDirection.ltr}) =>
    MaterialApp(
      theme: ThemeData(visualDensity: VisualDensity.compact),
      home: Scaffold(
        body: Directionality(textDirection: direction, child: child),
      ),
    );

Widget _field(Key key, [double width = 220]) => SizedBox(
  width: width,
  child: TextField(key: key),
);

Widget _copy({
  double width = 280,
  double gap = 8,
  double titleSize = 18,
  double? titleHeight,
  TextAlign align = TextAlign.center,
  int? limit,
}) => SizedBox(
  width: width,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'Empty',
        key: _a,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: titleSize, height: titleHeight),
      ),
      SizedBox(height: gap),
      Text(
        'A short private sentence with a few soft wraps.',
        key: _b,
        maxLines: limit,
        textAlign: align,
        style: const TextStyle(fontSize: 14),
      ),
    ],
  ),
);

void main() {
  testWidgets('a named third-party field must contain one actual editor', (
    tester,
  ) async {
    Widget sample(Widget child) => _page(
      SizedBox(
        width: 220,
        child: Column(
          spacing: 12,
          children: [
            TextFormField(key: _a, child: child),
            const TextField(key: _b),
          ],
        ),
      ),
    );
    await tester.pumpWidget(sample(const TextField()));
    expect(_audit('fieldPair')['passed'], true);
    for (final wrong in [
      const Text('Value'),
      const Column(children: [TextField(), TextField()]),
    ]) {
      await tester.pumpWidget(sample(wrong));
      expect(_audit('fieldPair')['reason'], contains('TextField'));
    }
  });

  testWidgets('a pair may wrap, with reading order preserved', (tester) async {
    final children = [
      _field(_a),
      const SizedBox(width: 12, height: 12),
      _field(_b),
    ];
    await tester.pumpWidget(_page(Column(children: children)));
    final vertical = _audit('fieldPair');
    expect(vertical['passed'], true, reason: '$vertical');
    expect(vertical['actual'], contains('stack widths 220/220, gap 12'));
    await tester.pumpWidget(
      _page(Row(children: children), direction: TextDirection.rtl),
    );
    final rtl = _audit('fieldPair');
    expect(rtl['passed'], true, reason: '$rtl');
    expect(rtl['actual'], contains('row widths 220/220, gap 12'));
    await tester.pumpWidget(_page(Row(children: children.reversed.toList())));
    expect(_audit('fieldPair')['passed'], false);
  });

  testWidgets(
    'distinguishes bad spacing, widths, offsets and clipping from missing fields',
    (tester) async {
      for (final item in [
        Row(children: [_field(_a), _field(_b)]),
        Row(spacing: 16, children: [_field(_a), _field(_b, 170)]),
        Column(spacing: 16, children: [_field(_a, 600), _field(_b, 600)]),
        Row(spacing: 16, children: [_field(_a, 90), _field(_b, 90)]),
        Column(
          spacing: 16,
          children: [
            _field(_a),
            Padding(
              padding: const EdgeInsets.only(left: 16),
              child: _field(_b),
            ),
          ],
        ),
        SizedBox(
          height: 96,
          child: ListView(
            children: [_field(_a), const SizedBox(height: 16), _field(_b)],
          ),
        ),
      ]) {
        await tester.pumpWidget(_page(item));
        final row = _audit('fieldPair');
        expect(row['passed'], false, reason: '$row');
        expect(row['source'], contains('composition_patterns_test.dart'));
      }
      await tester.pumpWidget(_page(_copy()));
      expect(_audit('fieldPair')['reason'], contains('TextField'));
      expect(_audit('primaryAction')['reason'], contains('button'));
    },
  );

  testWidgets(
    'ignores trailing space when comparing centered wrapped lines, never forwards copy',
    (tester) async {
      await tester.pumpWidget(_page(_copy()));
      final row = _audit('emptyState');
      expect(row['passed'], true, reason: '$row');
      expect(row['actual'], contains('gap 8'));
      expect(jsonEncode(row), isNot(contains('private')));
      await tester.pumpWidget(_page(_copy(titleHeight: 0.85)));
      expect(_audit('emptyState')['passed'], true);
      await tester.pumpWidget(_page(_copy(align: TextAlign.start)));
      // Both Text boxes still fill the same column.
      expect(_audit('emptyState')['passed'], false);
    },
  );

  testWidgets('requires stronger type, grouping and visible explanation', (
    tester,
  ) async {
    for (final copy in [
      _copy(titleSize: 12),
      _copy(gap: 36),
      _copy(limit: 1),
    ]) {
      await tester.pumpWidget(_page(copy));
      expect(_audit('emptyState')['passed'], false);
    }
    await tester.pumpWidget(_page(Row(children: [_field(_a), _field(_b)])));
    expect(_audit('emptyState')['reason'], contains('plain Text'));
  });

  testWidgets('reports a real bottom inset separately from a layout clip', (
    tester,
  ) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 30);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            height: 48,
            child: FilledButton(
              key: _a,
              onPressed: () {},
              child: const Text('Reset'),
            ),
          ),
        ),
      ),
    );
    final row = _audit('primaryAction');
    expect(row['passed'], false);
    expect(row['actual'], contains('keyboard clip'));
    expect(row['expected'], contains('inset'));
  });

  testWidgets('other button libraries need a real press callback', (
    tester,
  ) async {
    await tester.pumpWidget(_page(const LibraryButton(key: _a)));
    expect(_audit('primaryAction')['actual'], contains('disabled'));
    await tester.pumpWidget(_page(LibraryButton(key: _a, onPressed: () {})));
    expect(_audit('primaryAction')['passed'], true);
  });

  testWidgets(
    'checks actual button size after density, hit testing and clipping without tapping',
    (tester) async {
      var taps = 0;
      Widget button({bool enabled = true, bool compact = false}) =>
          FilledButton(
            key: _a,
            style: FilledButton.styleFrom(
              visualDensity: compact ? null : VisualDensity.standard,
              minimumSize: const Size(48, 48),
            ),
            onPressed: enabled ? () => taps++ : null,
            child: const Text('Submit'),
          );
      await tester.pumpWidget(_page(button()));
      expect(_audit('primaryAction')['passed'], true);
      await tester.pumpWidget(_page(button(compact: true)));
      await tester.pumpAndSettle();
      final compact = _audit('primaryAction');
      expect(compact['passed'], false, reason: '$compact');
      expect(compact['actual'], contains('40dp'));
      await tester.pumpWidget(_page(button(enabled: false)));
      expect(_audit('primaryAction')['actual'], contains('disabled'));
      await tester.pumpWidget(_page(AbsorbPointer(child: button())));
      expect(_audit('primaryAction')['actual'], contains('blocked'));
      await tester.pumpWidget(
        _page(
          Transform.translate(offset: const Offset(0, -10), child: button()),
        ),
      );
      final clipped = _audit('primaryAction');
      expect(clipped['passed'], false, reason: '$clipped');
      expect(clipped['actual'], contains('38dp'));
      Widget outside() =>
          Transform.translate(offset: const Offset(0, -2000), child: button());
      await tester.pumpWidget(_page(outside()));
      final outsideResult = _audit('primaryAction');
      expect(outsideResult['passed'], false);
      expect(outsideResult['actual'], contains('fully clipped'));
      for (final hidden in [
        Opacity(opacity: 0, child: outside()),
        Offstage(child: outside()),
        const SizedBox(),
      ]) {
        await tester.pumpWidget(_page(hidden));
        expect(
          _audit('primaryAction')['reason'],
          contains('0 visible matches'),
        );
      }
      expect(taps, 0);
    },
  );
}
