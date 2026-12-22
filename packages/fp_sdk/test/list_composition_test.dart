import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/ui_health_auditor.dart';

Widget _page({
  bool cards = false,
  bool subtitles = false,
  int count = 4,
  bool flat = false,
  bool custom = false,
  bool icon = false,
  bool varied = false,
  double? secondary,
  FontWeight? weight,
  bool selected = false,
  double shift = 0,
  bool rtl = false,
  double height = 500,
}) {
  const text = TextStyle(
    fontSize: 15,
    color: Colors.black,
    fontWeight: FontWeight.w400,
    letterSpacing: 0,
  );
  Widget buildRow(int i) {
    final tile = ListTile(
      onTap: () {},
      selected: selected && i == 1,
      leading: icon
          ? Icon(Icons.article, size: varied && i == 2 ? 28 : 20)
          : null,
      contentPadding: EdgeInsetsDirectional.only(
        start: 16 + (i == 2 ? shift : 0),
        end: 16,
      ),
      title: Text('private title $i', style: text),
      subtitle: subtitles
          ? Text(
              'private subtitle $i',
              style: secondary != null
                  ? text.copyWith(
                      fontSize: secondary,
                      fontWeight: weight,
                      color: custom ? Colors.grey : null,
                    )
                  : flat
                  ? (custom ? text.copyWith(color: Colors.grey) : text)
                  : null,
            )
          : null,
    );
    return cards ? Card(child: tile) : tile;
  }

  return MaterialApp(
    home: Scaffold(
      body: Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: SizedBox(
          height: height,
          child: ListView.builder(
            itemCount: count,
            itemBuilder: (_, i) => buildRow(i),
          ),
        ),
      ),
    ),
  );
}

void main() {
  Future<Map> check(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(page);
    await tester.pumpAndSettle();
    final report = UiHealthAuditor.audit(designQuality: true);
    for (final key in ['cardStack', 'rowAlignment', 'weakHierarchy']) {
      expect(report[key].toString(), isNot(contains('private')));
    }
    return report;
  }

  testWidgets('repeated simple cards include measured overhead once per list', (
    tester,
  ) async {
    final row = (await check(tester, _page(cards: true)))['cardStack'];
    expect(row.single['details'], contains('32dp'));
    expect(row.single['source'], contains('list_composition_test.dart'));
    expect(UiHealthAuditor.audit()['cardStack'], isNull);
  });
  testWidgets('keep richer cards, selection and cached rows out of advice', (
    tester,
  ) async {
    for (final page in [
      _page(cards: true, subtitles: true),
      _page(cards: true, selected: true),
      _page(cards: true, count: 10, height: 190),
      _page(cards: true, count: 3),
    ]) {
      expect((await check(tester, page))['cardStack'], isNull);
    }
  });
  testWidgets('weak title advice needs repeated identical type and color', (
    tester,
  ) async {
    final data = await check(tester, _page(subtitles: true, flat: true));
    expect(data['weakHierarchy'].single['details'], contains('textTheme.'));
    for (final page in [
      _page(subtitles: true),
      _page(subtitles: true, flat: true, custom: true),
      _page(subtitles: true, flat: true, count: 2),
    ]) {
      expect((await check(tester, page))['weakHierarchy'], isNull);
    }
  });
  testWidgets('distinguish a repeated stronger subtitle from competing cues', (
    tester,
  ) async {
    for (final page in [
      _page(subtitles: true, secondary: 18),
      _page(subtitles: true, secondary: 15, weight: FontWeight.w600),
    ]) {
      final result = await check(tester, page);
      expect(
        result['weakHierarchy'].single['details'],
        contains('outweigh titles'),
      );
    }
    for (final page in [
      _page(subtitles: true, secondary: 16),
      _page(subtitles: true, secondary: 18, custom: true),
      _page(subtitles: true, secondary: 18, weight: FontWeight.w300),
      _page(subtitles: true, secondary: 15, weight: FontWeight.w500),
      _page(subtitles: true, secondary: 18, selected: true),
    ]) {
      expect((await check(tester, page))['weakHierarchy'], isNull);
    }
  });
  testWidgets(
    'equal icon widths permit title alignment checks in either direction',
    (tester) async {
      for (final rtl in [true, false]) {
        final result = await check(
          tester,
          _page(icon: true, shift: 8, rtl: rtl),
        );
        expect(result['rowAlignment'].single['details'], contains('3 peers'));
        expect(
          (await check(
            tester,
            _page(icon: true, varied: true, shift: 8, rtl: rtl),
          ))['rowAlignment'],
          isNull,
        );
      }
    },
  );
  testWidgets(
    'compare title insets in reading direction without flagging section breaks',
    (tester) async {
      for (final rtl in [true, false]) {
        final data = await check(tester, _page(shift: 8, rtl: rtl));
        expect(
          data['rowAlignment'].single['details'],
          contains('24dp in, 3 peers use 16dp'),
        );
      }
      for (final gap in [0.0, 1.0, 32.0]) {
        expect(
          (await check(tester, _page(shift: gap)))['rowAlignment'],
          isNull,
        );
      }
    },
  );
}
