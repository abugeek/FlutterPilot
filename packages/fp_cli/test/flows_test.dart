import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/flow_recording.dart';
import 'package:flutterpilot_cli/src/flow_guard.dart';
import 'package:test/test.dart';

void main() {
  test('a linked flow still triggers a check', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final root = Directory('${dir.path}/app')..createSync();
    final flows = Directory('${root.path}/flutterpilot/flows')
      ..createSync(recursive: true);
    Link('${flows.path}/linked.json').createSync('${dir.path}/missing.json');
    expect(FlowGuard(root.path).hasFlows, true);
  }, skip: Platform.isWindows);

  test('recording cannot follow a linked directory outside the app', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final root = Directory('${dir.path}/app')..createSync();
    Link('${root.path}/flutterpilot').createSync(dir.path);
    final file = File('${root.path}/flutterpilot/flows/test.json');
    expect(() => appendFlowSteps(file, []), throwsStateError);
    expect(file.existsSync(), false);
  }, skip: Platform.isWindows);

  test('recording refuses credential values outside typed fields', () {
    for (final args in [
      {'route': '/go?token=synthetic'},
      {'body': '{"api_key":"synthetic"}'},
      {'route': '/go?user_pin=1234'},
      {'text': 'auth=synthetic'},
      {'text': 'Bearer synthetic'},
    ]) {
      expect(
        () => recordingSteps('mock_http_response', args),
        throwsStateError,
      );
    }
  });

  test('unsupported inputs are refused before any plan step', () {
    final tap = {
      'tool': 'tap_widget',
      'arguments': {'key': 'Open'},
    };
    expect(
      recordingSteps('execute_action_chain', {
        'steps': [tap],
      }),
      [tap],
    );
    for (final tool in ['press_key', 'fill_form', 'enterText']) {
      final args = {'key': 'x', 'text': 'private'};
      expect(() => recordingSteps(tool, args), throwsStateError);
      expect(
        () => recordingSteps('execute_action_chain', {
          'steps': [
            tap,
            {'tool': tool, 'arguments': args},
          ],
        }),
        throwsStateError,
      );
    }
  });

  test('typing requires explicit SDK approval of the whole chain', () {
    final args = {'key': 'Search', 'text': 'sample'};
    expect(recordingSteps('enter_text', args), hasLength(1));
    expect(recordingSteps('press_key', {'key': 'enter'}), hasLength(1));
    expect(() => recordingSteps('press_key', {'key': 'x'}), throwsStateError);
    expect(
      () => recordingSteps('enter_text', {...args, 'submit': true}),
      throwsStateError,
    );
    final verdict = {'completedSteps': 1, 'totalSteps': 1, 'passed': true};
    expect(approvedRecording(verdict, 1), isFalse);
    expect(
      approvedRecording({...verdict, 'recordableText': false}, 1),
      isFalse,
    );
    expect(approvedRecording({...verdict, 'recordableText': true}, 2), isFalse);
    expect(approvedRecording({...verdict, 'recordableText': true}, 1), isTrue);
  });

  test('a second process cannot overwrite a concurrent append', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/flutterpilot/flows/test.json');
    appendFlowSteps(file, [
      {
        'tool': 'tap_widget',
        'arguments': {'key': 'a' * 500000},
      },
    ]);
    final script = File('${dir.path}/writer.dart')
      ..writeAsStringSync(r'''
import 'dart:io';
import 'package:flutterpilot_cli/src/flow_recording.dart';
void main(List<String> args) {
  stdout.writeln('ready');
  stdin.readLineSync();
  appendFlowSteps(File(args.first), [{'tool':'tap_widget','arguments':{'key':'$pid'}}]);
}
''');
    final writers = await Future.wait([
      for (var i = 0; i < 2; i++)
        Process.start(Platform.resolvedExecutable, [
          '--packages=.dart_tool/package_config.json',
          script.path,
          file.path,
        ]),
    ]);
    try {
      await Future.wait(writers.map((w) => w.stdout.first));
      for (final writer in writers) {
        writer.stdin.writeln('go');
      }
      for (final writer in writers) {
        expect(await writer.exitCode, 0);
      }
      expect((jsonDecode(file.readAsStringSync())['steps'] as List).length, 3);
    } finally {
      for (final writer in writers) {
        await writer.stdin.close();
        await writer.exitCode;
      }
    }
  });

  test('session appends in order and preserves scenario metadata', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/flutterpilot/flows/test.json');
    final tap = {
      'tool': 'tap_widget',
      'arguments': {'key': 'Open'},
    };
    final check = {
      'tool': 'assert_widget',
      'arguments': {'text': 'Saved'},
    };
    appendFlowSteps(file, [tap]);
    final plan = jsonDecode(file.readAsStringSync()) as Map;
    plan['scenario'] = 'local';
    file.writeAsStringSync(jsonEncode(plan));
    appendFlowSteps(file, [check]);
    expect(jsonDecode(file.readAsStringSync()), {
      'steps': [tap, check],
      'scenario': 'local',
    });
  });
}
