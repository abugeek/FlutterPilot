import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

Map _audit() => UiHealthAuditor.audit(designQuality: true);

Widget _page({
  double start = 16,
  double end = 16,
  Set<int> inset = const {},
  bool rtl = false,
  bool list = true,
  bool split = false,
  bool tiles = false,
  int layers = 0,
  int count = 4,
  double inner = 8,
  double between = 8,
  double height = 56,
}) {
  Widget item(int i) {
    Widget content = SizedBox(height: height, child: const Text('private'));
    if (tiles) {
      content = i.isEven
          ? const ListTile(title: Text('private'))
          : SwitchListTile(
              value: true,
              onChanged: (_) {},
              title: const Text('private'),
            );
    } else {
      content = DecoratedBox(
        decoration: const BoxDecoration(color: Colors.white),
        child: content,
      );
    }
    if (i < layers) {
      content = Card(
        margin: EdgeInsets.zero,
        child: Padding(padding: EdgeInsets.all(inner), child: content),
      );
    }
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        start + (inset.contains(i) ? 12 : 0),
        0,
        end,
        between,
      ),
      child: content,
    );
  }

  final rows = List.generate(count, item);
  final page = list
      ? ListView(children: rows)
      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  return MaterialApp(
    home: Scaffold(
      body: Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: split
            ? Row(
                children: [
                  const SizedBox(width: 80),
                  Expanded(child: page),
                ],
              )
            : page,
      ),
    ),
  );
}

void _width(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 840);
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets(
    'a third visible row exposes both its offset and the shared excess padding',
    (tester) async {
      _width(tester, 400);
      await tester.pumpWidget(
        _page(start: 56, inset: {1}, layers: 3, count: 3),
      );
      final findings = _audit();
      expect(findings['panelGutters'], hasLength(1));
      expect(findings['panelAlignment'], hasLength(1));
      expect(findings['nestedPanels'].single['details'], contains('48dp'));
    },
  );

  for (final rtl in [false, true]) {
    testWidgets(
      'uses directional insets and measures a single outlier (rtl $rtl)',
      (tester) async {
        _width(tester, 400);
        for (final tiles in [false, true]) {
          await tester.pumpWidget(
            _page(rtl: rtl, tiles: tiles, inset: {1}, start: 56),
          );
          final result = _audit();
          final odd = result['panelAlignment'].single;
          expect(odd['details'], contains('width 316dp vs 328dp'));
          expect(odd['details'], contains('12dp start, 0dp end'));
          expect(odd['source'], isNotEmpty);
          expect(odd['widget'], 'Padding');
          final gutters = result['panelGutters'].single;
          expect(gutters['widget'], 'Padding');
          expect(gutters['details'], contains('3 rows use 328 of 400dp'));
          expect(gutters['details'], contains('Start 56dp, end 16dp'));
          expect(jsonEncode([odd, gutters]), isNot(contains('private')));
        }
      },
    );
  }
  testWidgets(
    'excess padding is measured on a phone column or list, never a sidebar',
    (tester) async {
      _width(tester, 400);
      for (final list in [false, true]) {
        await tester.pumpWidget(_page(start: 64, end: 64, list: list));
        expect(_audit()['panelGutters'], hasLength(1));
        await tester.pumpWidget(
          _page(start: 64, end: 64, list: list, split: true),
        );
        expect(_audit()['panelGutters'], isNull);
      }
      tester.view.physicalSize = const Size(900, 840);
      await tester.pumpWidget(_page(start: 160, end: 160));
      expect(_audit()['panelGutters'], isNull);
    },
  );
  testWidgets(
    'counts repeated decorative shells and ignores small insets and lone wrappers',
    (tester) async {
      _width(tester, 400);
      await tester.pumpWidget(_page(layers: 4));
      final hint = _audit()['nestedPanels'].single;
      expect(hint['details'], contains('64dp in height'));
      expect(hint['source'], isNotEmpty);
      expect(jsonEncode(hint), isNot(contains('private')));
      for (final w in [
        _page(layers: 1),
        _page(layers: 4, inner: 4),
        _page(layers: 4, tiles: true),
      ]) {
        await tester.pumpWidget(w);
        expect(_audit()['nestedPanels'], isNull);
      }
    },
  );
  testWidgets(
    'ignores partial, sparse, deliberately alternating and short runs',
    (tester) async {
      _width(tester, 400);
      for (final w in [
        _page(),
        _page(inset: {1, 3}),
        _page(inset: {1}, count: 2),
        _page(inset: {1}, between: 40),
        _page(start: 64, end: 64, height: 280, count: 3),
        _page(start: 128, end: 128, height: 20),
      ]) {
        await tester.pumpWidget(w);
        final result = _audit();
        for (final kind in ['panelGutters', 'panelAlignment', 'nestedPanels']) {
          expect(result[kind], isNull);
        }
      }
    },
  );
}
