import 'dart:convert';
import 'dart:io';

import 'package:fp_cli/src/commands/session_command.dart';
import 'package:test/test.dart';

void main() {
  test('recording refuses credential values outside typed fields', () {
    for (final args in [
      {'route': '/go?token=synthetic'},
      {'body': '{"api_key":"synthetic"}'},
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

  test('session appends in order and preserves scenario metadata', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/flows/test.json');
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
