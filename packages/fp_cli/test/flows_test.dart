import 'dart:convert';
import 'dart:io';

import 'package:fp_cli/src/commands/session_command.dart';
import 'package:test/test.dart';

void main() {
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
