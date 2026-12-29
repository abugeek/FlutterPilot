import 'dart:convert';
import 'dart:io';

import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/action_chain.dart';
import 'package:fp_server/src/app_launcher.dart';
import 'package:fp_server/src/task_flow.dart';
import 'package:test/test.dart';

void main() {
  const ChainStep tap = (tool: 'tap_widget', arguments: {'key': 'Place order'});
  const ChainStep check = (
    tool: 'assert_widget',
    arguments: {'text': 'Paid 14', 'exact': true},
  );
  const ChainStep input = (
    tool: 'enter_text',
    arguments: {'key': 'quantity', 'text': '2'},
  );
  final before = [input, tap, check];

  for (final restart in [false, true]) {
    test(
      'preserves setup and an independent check across restart=$restart',
      () {
        final task = TaskFlow()
          ..add(before, approved: true)
          ..reload(restart: restart);
        expect(() => task.plans('order', []), throwsFormatException);
        expect(() => task.plans('order', [tap]), throwsFormatException);
        task.add([tap, check], approved: true);
        expect(task.plans('order', []), {
          'order-before': before,
          'order': [if (!restart) ...before, tap, check],
        });
      },
    );
  }

  test('labels built from app copy can be saved, other text cannot', () {
    final lib = Directory.systemTemp.createTempSync();
    addTearDown(() => lib.deleteSync(recursive: true));
    File('${lib.path}/main.dart').writeAsStringSync(
      r"""final day = 'Saturday', film = 'Moss', part = 'SL-A';
      final a = '$day · $time', b = 'Materials ${money(x)}', c = 'Doors open $time', d = '${h}h $m min on site', e = '$n part${n == 1 ? '' : 's'} used';""",
    );
    final copy = TaskCopy(lib);
    for (final label in [
      'Saturday · 12:10',
      r'Materials $17.50',
      'Doors open 23:45',
      'SL-A × 2',
      '1h 30 min on site',
      '11:55',
      'Back',
      '6 parts used',
    ]) {
      expect(copy.permits(label), isTrue, reason: label);
    }
    for (final label in [
      'Saturday · Taylor',
      'Mossley',
      'Moss 555 123 1234',
      '12/7/90',
      'Materials Ann',
    ]) {
      expect(copy.permits(label), isFalse, reason: label);
    }
    expect(
      copy.refused((tool: 'tap_widget', arguments: {'key': 'Taylor'})),
      'Taylor',
    );
  });

  test(
    'a failed check keeps the steps before it, a failed action does not',
    () {
      List<ChainStep>? kept(List<ChainStep> steps, int failed) =>
          TaskFlow.beforeFailedCheck('execute_action_chain', steps, {
            'completedSteps': failed - 1,
            'failedStep': failed,
          });
      expect(kept([input, tap, check], 3), [input, tap]);
      expect(kept([input, tap, check], 2), isNull);
      expect(kept([input, check], 9), isNull);
      expect(TaskFlow.beforeFailedCheck('assert_widget', null, null), isEmpty);
      expect(TaskFlow.beforeFailedCheck('tap_widget', null, null), isNull);
    },
  );

  test('a tap that waits is saved as a tap and a wait', () {
    final task = TaskFlow()
      ..add([
        (
          tool: 'tap_widget',
          arguments: {'key': 'Confirm', 'waitFor': 'Pass', 'timeoutMs': 900},
        ),
      ], approved: true);
    expect(
      jsonEncode(
        task
            .plans('order', [check])['order']!
            .map((s) => [s.tool, s.arguments])
            .toList(),
      ),
      jsonEncode([
        [
          'tap_widget',
          {'key': 'Confirm'},
        ],
        [
          'wait_for',
          {'key': 'Pass', 'timeoutMs': 900},
        ],
        [check.tool, check.arguments],
      ]),
    );
  });

  test('never splice around a failure, private input or unsupported step', () {
    final task = TaskFlow();
    for (final step in <ChainStep>[
      input,
      (tool: 'fill_form', arguments: {}),
      (tool: 'press_key', arguments: {'key': 'A'}),
      (tool: 'tap_widget', arguments: {'key': '#12'}),
      (tool: 'tap_widget', arguments: {'key': 'a@example.invalid'}),
      (tool: 'assert_widget', arguments: {'text': '555-123-1234'}),
      (tool: 'assert_widget', arguments: {'text': 'Bearer abcdefg'}),
      (tool: 'enter_text', arguments: {'key': 'name', 'text': 'A Person'}),
      (tool: 'enter_text', arguments: {'key': 'password', 'text': 'sample'}),
    ]) {
      task.add([step], approved: step != input);
      task.reload(restart: false);
      expect(() => task.plans('order', [check]), throwsFormatException);
      task.reload(restart: true);
      expect(task.problem, isNull);
    }
    task.drop('failed step');
    expect(() => task.plans('order', [check]), throwsFormatException);
  });

  test(
    'idle advice uses resolved SDK and launch config without writing or launching',
    () {
      final root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      void put(String path, String data) => (File(
        '${root.path}/$path',
      )..createSync(recursive: true)).writeAsStringSync(data);
      put(
        'pubspec.yaml',
        'name: demo\ndependencies:\n  flutter:\n    sdk: flutter\n',
      );
      put('lib/main.dart', '');
      void packages(bool sdk) => put(
        '.dart_tool/package_config.json',
        jsonEncode({
          'packages': [
            if (sdk) {'name': 'fp_sdk', 'rootUri': '../'},
          ],
        }),
      );
      packages(false);
      expect(nextLaunch([root]), contains('inspection only'));
      expect(nextLaunch([root]), isNot(contains('"headless"')));
      packages(true);
      put('lib/headless.dart', '');
      expect(nextLaunch([root]), contains('launch_app(device: "headless")'));
      expect(
        Directory('${root.path}/.dart_tool/flutterpilot').existsSync(),
        isFalse,
      );
      put(launchConfigFile, '{"command":["./run.sh"]}');
      expect(nextLaunch([root]), contains('configured device'));
      put(launchConfigFile, r'{"command":["flutter","run","-d","${device}"]}');
      expect(nextLaunch([root]), contains('using flutterpilot/launch.json'));
    },
  );

  test('comments and text between literals are not public app labels', () {
    final lib = Directory.systemTemp.createTempSync();
    addTearDown(() => lib.deleteSync(recursive: true));
    File('${lib.path}/main.dart').writeAsStringSync(
      """// Local example: 'Private Name'
const choices = ['A', 'B'];
""",
    );
    final copy = TaskCopy(lib);
    expect(copy.permits('Private Name'), isFalse);
    expect(copy.permits('A'), isTrue);
  });

  test(
    'offers a source-backed exact label only and rejects stale acceptance',
    () async {
      final root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      final file = File('${root.path}/flutterpilot/flows/pay.json')
        ..createSync(recursive: true);
      final lib = Directory('${root.path}/lib')..createSync();
      File('${lib.path}/main.dart').writeAsStringSync(
        r"""void build() { Text('Paid ${units * 8}'); Text('Paid today'); Text('Balance'); Text('Not paid 16'); Text('Paid -16'); }""",
      );
      final copy = TaskCopy(lib);
      expect(copy.permits("TextButton['Balance']"), isTrue);
      expect(copy.permits('Paid 16'), isTrue);
      expect(copy.permits('Paid Taylor'), isFalse);
      file.writeAsStringSync(
        jsonEncode([
          {'tool': 'assert_widget', 'arguments': check.arguments},
        ]),
      );
      final flow = HeadlessFlow.read(root, file);
      String? hint(List<String> labels, {bool loading = false}) =>
          flowChangeHint(root, flow, 1, {'labels': labels, 'loading': loading});
      final id = flow.changeId(1, 'Paid 16');
      expect(
        hint(['Balance', 'Paid 16']),
        contains(
          "Step 1 expected \"Paid 14\", saw \"Paid 16\" on screen. Only if intended: fp flows --accept $id 'Paid 16'",
        ),
      );
      expect(hint(['Paid 16', 'Paid today']), isNull);
      expect(hint(['Balance']), isNull);
      expect(hint(['Not paid 16']), isNull);
      expect(hint(['Paid -16']), isNull);
      await expectLater(
        acceptFlowChange(root, flow.changeId(1, 'Balance'), 'Balance'),
        throwsFormatException,
      );
      expect(hint(['Paid 16', 'Pay'], loading: false), isNotNull);
      expect(hint(['Paid 16'], loading: true), isNull);
      expect(hint(['Paid by someone']), isNull);
      expect(hint(['Paid 14', 'Paid 16']), isNull);
      expect(hint(["Paid '\$(unsafe)'"]), isNull);
      await expectLater(
        acceptFlowChange(root, id, 'Paid 17'),
        throwsFormatException,
      );
      file.writeAsStringSync(' ', mode: FileMode.append);
      await expectLater(
        acceptFlowChange(root, id, 'Paid 16'),
        throwsFormatException,
      );
      expect(file.readAsStringSync(), contains('Paid 14'));
    },
  );
}
