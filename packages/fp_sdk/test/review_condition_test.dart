import 'dart:ui' show FlutterView;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/app_settings_override.dart';
import 'package:fp_sdk/src/primary_view.dart';
import 'package:fp_sdk/src/review_condition.dart';
import 'package:fp_sdk/src/soft_keyboard.dart';

Future<T> settle<T>(WidgetTester tester, Future<T> result) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
  return result;
}

class _CompanionView extends Fake implements FlutterView {
  _CompanionView(this.viewId);
  @override
  final int viewId;
}

void main() {
  testWidgets(
    'settings and audits can distinguish a primary view from an auxiliary window',
    (tester) async {
      final view = primaryView!;
      expect(view.viewId, tester.view.viewId);
      expect(
        isSecondaryView(View(view: view, child: const SizedBox())),
        isFalse,
      );
      expect(
        isSecondaryView(
          View(view: _CompanionView(view.viewId + 1), child: const SizedBox()),
        ),
        isTrue,
      );
      expect(isSecondaryView(const SizedBox()), isFalse);
    },
  );
  final settings = AppSettingsOverride.instance;
  Future<void> start(WidgetTester tester) async {
    addTearDown(settings.reset);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
  }

  testWidgets(
    'a scoped keyboard clips hit tests and restores an existing override',
    (tester) async {
      await start(tester);
      await settle(tester, settings.setKeyboardInset(30));
      final original = settings.effectiveMedia();
      final result = await settle(
        tester,
        ReviewCondition.run('simulatedKeyboard', () async {
          final height =
              tester.view.physicalSize.height / tester.view.devicePixelRatio;
          expectSync(SoftKeyboard.topY, height - (height / 3).round());
          expectSync(SoftKeyboard.isVisible, isFalse);
          expectSync(settings.effectiveMedia()?.inset, (height / 3).round());
          return {'conditionPreview': 'png'};
        }),
      );
      expect(result['conditionPreview'], 'png');
      expect(result['condition']['verified'], isTrue);
      expect(result['condition']['restored'], isTrue);
      expect(SoftKeyboard.topY, isNull);
      expect(settings.effectiveMedia(), original);
      expect(settings.keyboardInset, 30);
      final missing = await ReviewCondition.run(
        'keyboardOpen',
        () async => throw StateError('unexpected'),
      );
      expect(missing['condition']['verified'], isFalse);
      expect(missing['unavailable'], contains('real keyboard'));
    },
  );

  testWidgets(
    'a throwing measurement restores the previous scale and releases the guard',
    (tester) async {
      await start(tester);
      await settle(tester, settings.setTextScale(1.4));
      final result = ReviewCondition.run('largeText', () async {
        expectSync(settings.effectiveTextScale(), 2);
        expectSync(ReviewCondition.measuring?.condition, 'largeText');
        try {
          await ReviewCondition.run('current', () async => {});
          fail('concurrent review accepted');
        } on StateError catch (e) {
          expectSync(e.message, contains('in progress'));
        }
        throw const FormatException('preview failed');
      });
      await settle(tester, expectLater(result, throwsFormatException));
      expect(settings.effectiveTextScale(), 1.4);
      expect(settings.textScale, 1.4);
      expect(ReviewCondition.measuring, isNull);
      final next = await ReviewCondition.run('current', () async => {});
      expect(next['condition']['scale'], 1.4);
    },
  );

  testWidgets('typing may precede the first keyboard metrics event', (
    tester,
  ) async {
    addTearDown(settings.reset);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TextField(autofocus: true))),
    );
    await tester.pumpAndSettle();
    final result = ReviewCondition.run('keyboardOpen', () async => {});
    await tester.pump(const Duration(milliseconds: 80));
    tester.view.viewInsets = const FakeViewPadding(bottom: 150);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect((await result)['condition']['verified'], isTrue);
  });

  testWidgets(
    'a checkpoint after mobile text entry waits through keyboard animation once',
    (tester) async {
      addTearDown(settings.reset);
      addTearDown(tester.view.resetViewInsets);
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TextField(focusNode: node)),
        ),
      );
      ReviewCondition.noteFieldFocus(node);
      node.requestFocus();
      await tester.pump();
      var calls = 0;
      final result = ReviewCondition.run('current', () async {
        calls++;
        return {};
      });
      await tester.pump(const Duration(milliseconds: 120));
      expect(calls, 0);
      for (final height in [60.0, 120.0, 210.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 80));
        expect(calls, 0);
      }
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        (await result)['condition']['deviceInset'],
        210 / tester.view.devicePixelRatio,
      );
      expect(calls, 1);
      tester.view.resetViewInsets();
      await tester.pump();
      final next = await ReviewCondition.run('current', () async => {});
      expect(next['condition']['deviceInset'], 0);
    },
  );

  testWidgets(
    'a hardware keyboard permits a current review but never proves keyboardOpen',
    (tester) async {
      addTearDown(settings.reset);
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TextField(focusNode: node)),
        ),
      );
      ReviewCondition.noteFieldFocus(node);
      node.requestFocus();
      await tester.pump();
      final current = ReviewCondition.run('current', () async => {});
      await tester.pump(const Duration(seconds: 2));
      expect((await current)['condition']['deviceInset'], 0);
      final open = ReviewCondition.run(
        'keyboardOpen',
        () async => throw StateError('unexpected'),
      );
      await tester.pump(const Duration(seconds: 2));
      expect((await open)['condition']['verified'], isFalse);
    },
  );

  testWidgets('checks the device inset before AND after capture', (
    tester,
  ) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 180);
    addTearDown(tester.view.resetViewInsets);
    await start(tester);
    final measured = await ReviewCondition.run('keyboardOpen', () async => {});
    expect(
      measured['condition']['deviceInset'],
      180 / tester.view.devicePixelRatio,
    );
    expect(measured['condition']['verified'], isTrue);
    final blocked = await ReviewCondition.run(
      'simulatedKeyboard',
      () async => throw StateError('unexpected'),
    );
    expect(blocked['condition']['verified'], isFalse);
    final changed = await ReviewCondition.run('keyboardOpen', () async {
      tester.view.resetViewInsets();
      return {'conditionPreview': 'stale'};
    });
    expect(changed['condition']['verified'], isFalse);
    expect(changed.containsKey('conditionPreview'), isFalse);
    await tester.pump();
  });
}
