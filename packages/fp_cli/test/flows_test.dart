import 'dart:convert';
import 'dart:io';

import 'package:fp_cli/src/commands/session_command.dart';
import 'package:test/test.dart';

void main() {
  test('recording refuses typing before a direct call or any plan step', () {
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
    for (final tool in ['enter_text', 'press_key', 'fill_form', 'enterText']) {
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
