import 'dart:convert';
import 'dart:developer' show ServiceExtensionResponse;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    final output = debugPrint;
    FlutterPilot.initialize();
    debugPrint = output;
  });

  Future<ServiceExtensionResponse> call(
    String suffix, [
    Map<String, String> args = const {},
  ]) => FlutterPilot.debugCallExtension('ext.flutterpilot.$suffix', args);
  Future<Map> chain(
    List<Map<String, Object>> actions, {
    bool trace = false,
  }) async {
    final r = await call('executeActionChain', {
      'actions': jsonEncode(actions),
      if (trace) 'trace': 'true',
    });
    expect(r.isError(), isFalse, reason: r.errorDetail);
    return jsonDecode(r.result!) as Map;
  }

  testWidgets('flow visibility follows the layout past the engine surface', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(800, 600);
    addTearDown(t.view.reset);
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      const MaterialApp(
        home: Align(
          alignment: Alignment.bottomCenter,
          child: Text('Book trip'),
        ),
      ),
    );
    expect(t.getTopLeft(find.text('Book trip')).dy, greaterThan(600));
    final result = await chain([
      {
        'action': 'assert_widget',
        'target': 'Book trip',
        'matchText': true,
        'exact': true,
      },
    ]);
    expect(result['failure'], isNull);
  });

  testWidgets('failure evidence contains visible labels and no input values', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Text('New price', key: ValueKey('price')),
              Offstage(child: Text('Old price')),
              TextField(obscureText: true),
              CircularProgressIndicator(),
            ],
          ),
        ),
      ),
    );
    await t.enterText(find.byType(TextField), 'private');
    final r = await call('getSummary', {'failure': 'true'});
    final screen = jsonDecode(r.result!);
    expect(screen['loading'], isTrue);
    expect(
      screen['visible'],
      contains(
        allOf(containsPair('key', 'price'), containsPair('text', 'New price')),
      ),
    );
    expect(r.result, isNot(contains('Old price')));
    expect(r.result, isNot(contains('private')));
  });

  testWidgets('recording approval covers every actual field, even by focus', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(
                key: ValueKey('first'),
                decoration: InputDecoration(labelText: 'Search'),
              ),
              TextField(key: ValueKey('second'), obscureText: true),
              TextField(
                key: ValueKey('third'),
                decoration: InputDecoration(hintText: 'API Key'),
              ),
              TextField(key: ValueKey('user_pin')),
              TextField(key: ValueKey('pinInput')),
              TextField(key: ValueKey('otp_input')),
              TextField(key: ValueKey('cardNumber')),
            ],
          ),
        ),
      ),
    );
    Map<String, Object> type(String key) => {
      'action': 'enter_text',
      'target': key,
      'text': 'example',
    };
    for (final key in ['first', 'second', 'third']) {
      final response = await call('enterText', {'key': key, 'text': 'sample'});
      expect(jsonDecode(response.result!)['recordableText'], key == 'first');
    }
    expect((await chain([type('first')]))['recordableText'], true);
    for (final key in [
      'second',
      'third',
      'user_pin',
      'pinInput',
      'otp_input',
      'cardNumber',
    ]) {
      final result = await chain([type(key), type('first')]);
      expect(result['failure'], isNull);
      expect(result['recordableText'], false, reason: key);
    }
    await t.showKeyboard(find.byKey(const ValueKey('third')));
    expect((await chain([type('focused')]))['recordableText'], false);
  });

  testWidgets('a page key does not identify an anonymous focused field', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(key: ValueKey('page'), body: TextField()),
      ),
    );
    await t.showKeyboard(find.byType(TextField));
    final result = await chain([
      {'action': 'enter_text', 'target': 'focused', 'text': 'example'},
    ]);
    expect(result['failure'], isNull);
    expect(result['recordableText'], false);
  });

  testWidgets('trace is per request, numeric and opt-in', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: TextField(key: ValueKey('field'))),
      ),
    );
    final steps = [
      {'action': 'enter_text', 'target': 'field', 'text': 'first'},
      {
        'action': 'assert_widget',
        'target': 'field',
        'text': 'first',
        'exact': 'true',
      },
    ];
    final measured = await chain(steps, trace: true);
    expect(measured['failure'], isNull);
    final stages = measured['timingsUs'] as Map;
    expect(stages.keys, containsAll(['lookup', 'dispatch', 'settle', 'diff']));
    expect(stages.values, everyElement(isA<int>()));
    expect(stages, isNot(contains('quiet')));
    expect((await chain(steps)).containsKey('timingsUs'), isFalse);
    final value = await call('assertWidgetVisible', {
      'key': 'field',
      'text': 'first',
      'trace': 'true',
    });
    expect(jsonDecode(value.result!)['timingsUs']['lookup'], isA<int>());
  });

  testWidgets('a key on a wrapper is as actionable as its control', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Padding(
                key: const ValueKey('enabled'),
                padding: const EdgeInsets.all(4),
                child: FilledButton(onPressed: () {}, child: const Text('Go')),
              ),
              const Padding(
                key: ValueKey('disabled'),
                padding: EdgeInsets.all(4),
                child: FilledButton(onPressed: null, child: Text('Off')),
              ),
              const Padding(
                key: ValueKey('label'),
                padding: EdgeInsets.all(4),
                child: Text('Just text'),
              ),
              SizedBox(
                key: const ValueKey('card'),
                height: 200,
                width: 400,
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: TextButton(
                    onPressed: () {},
                    child: const Text('More'),
                  ),
                ),
              ),
              SizedBox(
                height: 200,
                child: NavigationDrawer(
                  onDestinationSelected: (_) {},
                  children: const [
                    NavigationDrawerDestination(
                      key: ValueKey('destination'),
                      icon: Icon(Icons.settings),
                      label: Text('Settings'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    Future<bool> actionable(String key) async => !(await call(
      'assertWidgetVisible',
      {'key': key, 'visibility': 'actionable'},
    )).isError();
    expect(await actionable('enabled'), isTrue);
    expect(await actionable('destination'), isTrue);
    expect(await actionable('disabled'), isFalse);
    expect(await actionable('label'), isFalse);
    expect(await actionable('card'), isFalse, reason: 'its center is empty');
  });

  testWidgets('present, visible, actionable and duplicate labels', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Opacity(
                opacity: 0,
                child: TextButton(
                  onPressed: () {},
                  child: const Text('Invisible'),
                ),
              ),
              const Opacity(opacity: 0, child: Text('Duplicate')),
              const Text('Duplicate'),
              const FilledButton(onPressed: null, child: Text('Disabled')),
              FilledButton(onPressed: () {}, child: const Text('Enabled')),
              const Switch(
                value: false,
                onChanged: null,
                key: ValueKey('disabledSwitch'),
              ),
              const ListTile(title: Text('Read-only row')),
              ClipRect(
                child: SizedBox(
                  width: 110,
                  height: 40,
                  child: Transform.translate(
                    offset: const Offset(150, 0),
                    child: const Text('Clipped'),
                  ),
                ),
              ),
              Transform.translate(
                offset: const Offset(0, 1000),
                child: const Text('Offscreen'),
              ),
            ],
          ),
        ),
      ),
    );
    Future<bool> check(String key, [String mode = 'visible']) async =>
        !(await call('assertWidgetVisible', {
          'key': key,
          'visibility': mode,
        })).isError();
    for (final label in ['Invisible', 'Offscreen', 'Clipped']) {
      expect(await check(label, 'present'), isTrue, reason: label);
      expect(await check(label), isFalse, reason: label);
      expect(
        PilotWidgetInspector.hasVisibleText(label, exact: true),
        isFalse,
        reason: label,
      );
    }
    expect(await check('Duplicate'), isTrue);
    expect(await check('Duplicate', 'actionable'), isFalse);
    expect(await check('Disabled'), isTrue);
    expect(await check('Disabled', 'actionable'), isFalse);
    expect(await check('disabledSwitch', 'actionable'), isFalse);
    expect(await check('Read-only row', 'actionable'), isFalse);
    expect(await check('Enabled', 'actionable'), isTrue);
    expect(
      (await chain([
        {
          'action': 'assert_widget',
          'target': 'Disabled',
          'visibility': 'actionable',
        },
      ]))['failure'],
      isNotNull,
    );
    expect(
      (await chain([
        {'action': 'wait_for', 'target': 'Disabled', 'visibility': 'visible'},
      ]))['failure'],
      isNull,
    );
  });

  testWidgets('only the specified field can prove a value, no secret echo', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            key: const ValueKey('form'),
            children: [
              const Text('wrong'),
              const Text('2.5 km', key: ValueKey('history.output.0')),
              const Text('1.5 km', key: ValueKey('history.output.1')),
              const SizedBox(key: ValueKey('container'), child: Text('label')),
              TextFormField(
                key: const ValueKey('distance'),
                initialValue: '1.5',
              ),
              TextFormField(
                key: const ValueKey('pin'),
                initialValue: 'sample-secret',
                obscureText: true,
              ),
            ],
          ),
        ),
      ),
    );
    Future<bool> check(String key, String value, {bool exact = true}) async {
      final args = {'key': key, 'text': value, 'exact': '$exact'};
      final direct = await call('assertWidgetVisible', args);
      final batch = await chain([
        {'action': 'assert_widget', ...args},
      ]);
      expect(batch['failure'] == null, !direct.isError());
      expect(
        '${direct.errorDetail} ${direct.result} $batch',
        isNot(contains('sample-secret')),
      );
      return !direct.isError();
    }

    expect(await check('history.output.0', '2.5 km'), isTrue);
    expect(await check('history.output.0', '1.5 km'), isFalse);
    expect(await check('history.output.0', '2.5'), isFalse);
    expect(await check('history.output.0', '2.5', exact: false), isTrue);
    expect(await check('container', 'label'), isFalse);
    expect(await check('wrong', 'wrong'), isFalse);
    expect(await check('distance', '1.5'), isTrue);
    expect(await check('distance', '1.'), isFalse);
    expect(await check('distance', '1.', exact: false), isTrue);
    expect(await check('distance', 'wrong'), isFalse);
    expect(await check('form', '1.5'), isFalse);
    expect(await check('pin', 'sample-secret'), isFalse);
  });

  testWidgets('wait lists preserve punctuation and reject malformed JSON', (
    t,
  ) async {
    await t.pumpWidget(const MaterialApp(home: Text('Welcome, Sam')));
    final label = await call('waitForCondition', {
      'anyOfJson': jsonEncode(['Welcome, Sam', 'Done']),
    });
    expect((jsonDecode(label.result!) as Map)['selector'], 'Welcome, Sam');
    expect(
      (await call('waitForCondition', {
        'anyOfJson': 'bad',
        'anyOf': 'Welcome',
      })).isError(),
      isTrue,
    );
    expect(
      (await call('waitForCondition', {'anyOf': 'Welcome,Done'})).isError(),
      isFalse,
    );
  });

  testWidgets(
    'waits and checks agree behind the keyboard, without dismissing it',
    (t) async {
      t.view.viewInsets = const FakeViewPadding(bottom: 720);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        const MaterialApp(
          home: Align(alignment: Alignment.bottomCenter, child: Text('Hidden')),
        ),
      );
      for (final ext in ['waitForWidget', 'waitForCondition']) {
        final res = await t.runAsync(
          () => call(ext, {'key': 'Hidden', 'timeoutMs': '1'}),
        );
        expect(res!.isError(), isTrue, reason: ext);
        expect(
          (await call(ext, {
            'key': 'Hidden',
            'visibility': 'present',
          })).isError(),
          isFalse,
        );
      }
      for (final action in ['wait_for', 'assert_widget']) {
        final res = await chain([
          {'action': action, 'target': 'Hidden'},
        ]);
        expect(res['failure'], isNotNull);
      }
    },
  );

  Future<String> failed(String suffix, Map<String, String> args) async {
    final result = await call(suffix, {...args, 'explainFailure': 'true'});
    expect(result.isError(), isTrue);
    final data = jsonDecode(result.errorDetail!) as Map;
    expect(data['fpAssertion'], 1);
    expect(data['message'], isA<String>());
    return data['failureKind'];
  }

  testWidgets(
    'distinguishes keyboard occlusion from clipping, absence and a visible disabled button',
    (t) async {
      t.view.viewInsets = const FakeViewPadding(bottom: 720);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        const MaterialApp(
          home: Stack(
            children: [
              Align(alignment: Alignment.bottomCenter, child: Text('Covered')),
              Align(
                alignment: Alignment.topLeft,
                child: FilledButton(
                  key: ValueKey('save'),
                  onPressed: null,
                  child: Text('Save'),
                ),
              ),
              Positioned(
                top: 35,
                child: Opacity(opacity: 0, child: Text('Hidden')),
              ),
              Positioned(top: 900, child: Text('OffstageRow')),
              Positioned(top: 990, child: Text('Twice')),
              Positioned(top: 1010, child: Text('Twice')),
            ],
          ),
        ),
      );
      expect(
        await failed('assertTextVisible', {'text': 'Covered', 'exact': 'true'}),
        'keyboardCovered',
      );
      expect(
        await failed('assertTextVisible', {'text': 'Cover', 'exact': 'true'}),
        'textNotVisible',
      );
      final match = await chain([
        {'action': 'assert_widget', 'target': 'Cover', 'matchText': 'true'},
      ]);
      expect(match['failureKind'], 'keyboardCovered');
      final cases = {
        'Covered': 'keyboardCovered',
        'Missing': 'notFound',
        'OffstageRow': 'notVisible',
        'Hidden': 'notVisible',
        'Twice': 'ambiguous',
      };
      for (final entry in cases.entries) {
        final args = {'key': entry.key};
        expect(
          await failed('assertWidgetVisible', args),
          entry.value,
          reason: entry.key,
        );
        final answer = await chain([
          {'action': 'assert_widget', ...args},
          {'action': 'tap', 'target': 'save'},
        ]);
        expect(answer['failureKind'], entry.value);
        expect(answer['executedCount'], 0);
        expect(answer['steps'].last['status'], 'skipped');
        expect(answer['postActionState']['keyboard'], isNotNull);
      }
      expect(
        await failed('assertWidgetVisible', {
          'key': 'save',
          'visibility': 'actionable',
        }),
        'notActionable',
      );
      expect(
        await failed('assertWidgetEnabled', {'key': 'save'}),
        'enabledMismatch',
      );
      expect(
        await failed('assertWidgetDisabled', {'key': 'Covered'}),
        'keyboardCovered',
      );
      final raw = await call('assertWidgetVisible', {'key': 'Covered'});
      expect(raw.errorDetail, contains('keyboard covers'));
      expect(raw.errorDetail, isNot(contains('fpAssertion')));
      expect(
        (await chain([
          {
            'action': 'assert_widget',
            'key': 'Covered',
            'visibility': 'present',
          },
        ])).containsKey('failureKind'),
        false,
      );
    },
  );

  testWidgets(
    'progress at failure is sampled before settlement and fixed gauges stay ordinary checks',
    (t) async {
      for (final loading in [true, false]) {
        await t.pumpWidget(
          MaterialApp(
            home: Column(
              children: [
                LinearProgressIndicator(value: loading ? null : 0.5),
                const Text('Public', key: ValueKey('label')),
              ],
            ),
          ),
        );
        final input = {'key': 'label', 'text': 'private-value'};
        final reply = await chain([
          {'action': 'assert_widget', ...input},
        ]);
        expect(reply['failureKind'], loading ? 'loading' : 'valueMismatch');
        expect(reply['failure'], isNot(contains('private-value')));
        expect(
          await failed('assertWidgetVisible', input),
          reply['failureKind'],
        );
        expect(
          await failed('assertTextVisible', {'text': 'Different'}),
          'textNotVisible',
        );
        expect(
          await failed('assertWidgetVisible', {'key': 'missing'}),
          'notFound',
        );
        expect(
          (await chain([
            {'action': 'assert_widget', 'key': 'missing'},
          ]))['failureKind'],
          'notFound',
        );
        expect(
          await failed('assertWidgetCount', {'type': 'Column', 'count': '99'}),
          loading ? 'loading' : 'countMismatch',
        );
        final pass = await chain([
          {'action': 'assert_widget', 'key': 'label'},
        ]);
        expect(pass.containsKey('failureKind'), isFalse);
      }
    },
  );

  testWidgets('guarded taps check route, identity and changed rows', (t) async {
    var taps = 0;
    Future<void> show(String text) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FilledButton(
              key: const ValueKey('go'),
              onPressed: () {
                taps++;
              },
              child: Text(text),
            ),
          ),
        ),
      );
    }

    await show('Open');
    final data =
        jsonDecode((await call('getInteractiveElements')).result!) as Map;
    final row = (data['elements'] as List).singleWhere((e) => e['key'] == 'go');
    final guard = {
      'guardRow': jsonEncode(row),
      'guardRoute': data['route']?.toString() ?? '',
      'key': 'go',
    };
    expect(
      (await call('tapWidget', {...guard, 'guardRoute': 'bad'})).isError(),
      isTrue,
    );
    expect(
      (await call('tapWidget', {...guard, 'x': '1', 'y': '1'})).isError(),
      isTrue,
    );
    expect(taps, 0);
    await show('Close');
    expect((await call('tapWidget', guard)).isError(), isTrue);
    expect(taps, 0);
    await show('Open');
    final response = await call('tapWidget', guard);
    expect(response.isError(), isFalse, reason: response.errorDetail);
    expect(taps, 1);
    await t.pump(const Duration(seconds: 1));
  });
}
