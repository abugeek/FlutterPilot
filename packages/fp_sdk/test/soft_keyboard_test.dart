import 'dart:convert';
import 'dart:developer' show ServiceExtensionResponse;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    final print = debugPrint;
    FlutterPilot.initialize();
    // initialize() routes debugPrint through its log buffer; widget tests
    // require the test binding's back. The extensions stay registered.
    debugPrint = print;
  });

  /// A phone-sized screen with the keyboard up: the Scaffold shrinks the
  /// body, so the button at the bottom is clipped (as on a 320x640 phone).
  Future<List<String>> setUpKeyboardScreen(
    WidgetTester tester, {
    bool keyboardCloses = true,
    bool resize = true,
  }) async {
    final taps = <String>[];
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        if (call.method == 'TextInput.hide' && keyboardCloses) {
          tester.view.viewInsets = FakeViewPadding.zero;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          resizeToAvoidBottomInset: resize,
          body: Column(
            children: [
              const TextField(),
              const SizedBox(height: 400),
              ElevatedButton(
                onPressed: () => taps.add('Bottom'),
                child: const Text('Bottom'),
              ),
            ],
          ),
        ),
      ),
    );
    tester.takeException(); // the keyboard makes the column overflow
    return taps;
  }

  Future<ServiceExtensionResponse> tap(WidgetTester tester, String target) =>
      tester
          .runAsync(() async {
            final call = FlutterPilot.debugCallExtension(
              'ext.flutterpilot.tapWidget',
              {'key': target},
            );
            var done = false;
            call.whenComplete(() => done = true);
            while (!done) {
              await tester.pump(const Duration(milliseconds: 16));
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            return call;
          })
          .then((r) => r!);

  testWidgets('isVisible follows the view insets', (tester) async {
    await setUpKeyboardScreen(tester);
    expect(SoftKeyboard.isVisible, isTrue);
    tester.view.viewInsets = FakeViewPadding.zero;
    expect(SoftKeyboard.isVisible, isFalse);
  });

  testWidgets('keyboard bounds are in logical pixels on a dense display', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1504);
    tester.view.devicePixelRatio = 2;
    tester.view.viewInsets = const FakeViewPadding(bottom: 410);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    expect(FlutterPilot.getAppSnapshot()['keyboard'], {
      'height': 205,
      'top': 547,
    });
    expect((await FlutterPilot.getPostActionState())['keyboard'], {
      'height': 205,
      'top': 547,
    });
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(FlutterPilot.getAppSnapshot(), isNot(contains('keyboard')));
    expect(
      await FlutterPilot.getPostActionState(),
      isNot(contains('keyboard')),
    );
  });

  testWidgets(
    'covered targets fail visibility and coordinate taps leave the keyboard alone',
    (tester) async {
      final taps = await setUpKeyboardScreen(tester, resize: false);
      for (final (extension, args) in [
        ('assertWidgetVisible', {'key': 'Bottom'}),
        ('assertTextVisible', {'text': 'Bottom'}),
        ('tapWidget', {'x': '42', 'y': '340'}),
      ]) {
        final res = await FlutterPilot.debugCallExtension(
          'ext.flutterpilot.$extension',
          args,
        );
        expect(res.isError(), isTrue, reason: extension);
      }
      expect(taps, isEmpty);
      expect(SoftKeyboard.isVisible, isTrue);
    },
  );

  testWidgets('a non-resizing screen cannot tap through the system keyboard', (
    tester,
  ) async {
    final taps = await setUpKeyboardScreen(tester, resize: false);
    final before = FlutterPilot.getAppSnapshot();
    final controls = before['interactiveElements'] as List;
    expect(controls.where((e) => e['text'] == 'Bottom'), isEmpty);
    final res = await tap(tester, 'Bottom');
    expect(res.isError(), isFalse, reason: res.errorDetail);
    expect(SoftKeyboard.isVisible, isFalse);
    expect(taps, ['Bottom']);
  });

  testWidgets('system Back closes the keyboard before consulting the router', (
    tester,
  ) async {
    await setUpKeyboardScreen(tester, resize: false);
    var routed = false;
    final old = NavigationTracker.customPopHandler;
    NavigationTracker.customPopHandler = () async {
      routed = true;
      return true;
    };
    addTearDown(() => NavigationTracker.customPopHandler = old);
    Future<Map> back() async {
      final result = await FlutterPilot.debugCallExtension(
        'ext.flutterpilot.pressBack',
        {'dismissKeyboard': 'true'},
      );
      return jsonDecode(result.result!) as Map;
    }

    final first = await tester.runAsync(back);
    expect(first?['keyboardDismissed'], isTrue);
    expect(first?['popped'], isFalse);
    expect(routed, isFalse);
    await tester.pump();
    expect((await back())['popped'], isTrue);
    expect(routed, isTrue);
  });

  testWidgets('a tap closes the keyboard to reach a button under it', (
    tester,
  ) async {
    final taps = await setUpKeyboardScreen(tester);
    final res = await tap(tester, 'Bottom');
    expect(res.isError(), isFalse, reason: res.errorDetail);
    expect(taps, ['Bottom']);
    expect(SoftKeyboard.isVisible, isFalse);
    expect(
      (jsonDecode(res.result!) as Map)['note'],
      contains('Closed the on-screen keyboard'),
    );
  });

  testWidgets('if the keyboard stays, the error says it is the keyboard', (
    tester,
  ) async {
    final taps = await setUpKeyboardScreen(tester, keyboardCloses: false);
    final res = await tap(tester, 'Bottom');
    expect(res.isError(), isTrue);
    expect(res.errorDetail, contains('on-screen keyboard covers it'));
    expect(taps, isEmpty);
  });
}
