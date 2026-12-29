import 'dart:io';

import 'package:fp_server/src/sdk_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('never replace a field when non-clearing input was requested', () {
    for (final key in ['clearFirst', 'clear_first']) {
      expect(
        validateSdkArguments('enter_text', {
          'text': 'tail',
          key: false,
        }, sdkProtocol),
        isNotNull,
      );
    }
  });
  test('checks cannot silently drop another expectation in a saved chain', () {
    for (final args in <Map<String, dynamic>>[
      {
        'text': 'Ready',
        'asserts': [
          {'text': 'Missing'},
        ],
      },
      {'text': 'Ready', 'enabled': false},
      {'text': 'Ready', 'type': 'Icon', 'count': 7},
      {'key': 'Save', 'count': 0},
      {'key': 'wrong', 'target': 'ready'},
      {
        'asserts': [
          {'text': 'Ready', 'enabled': null},
        ],
      },
      {
        'asserts': [
          {'key': 'Save', 'enabled': 'true'},
        ],
      },
      {
        'asserts': [
          {'key': 'Save', 'enabld': false},
        ],
      },
    ]) {
      expect(
        validateSdkArguments('assert_widget', args, sdkProtocol),
        isNotNull,
        reason: '$args',
      );
    }
  });

  test('pre-review clients explain the missing measurements', () {
    expect(protocolNote(2), contains('design inventory'));
  });

  test('the SDK in this repo carries the same number as the server', () {
    final sdk = File('../fp_sdk/lib/fp_sdk.dart').readAsStringSync();
    final declared = RegExp(
      r'static const protocol = (\d+);',
    ).firstMatch(sdk)?.group(1);
    expect(declared, '$sdkProtocol');
  });

  test('every protocol since the first says what it added', () {
    for (var v = 2; v <= sdkProtocol; v++) {
      expect(protocolAdds, contains(v));
    }
  });

  test('the same number says nothing', () {
    expect(protocolNote(sdkProtocol), isNull);
  });

  test('an older app SDK is told what it lacks and how to update', () {
    final note = protocolNote(1, server: 2)!;
    expect(note, contains('older than this server (protocol 1, server 2)'));
    expect(note, contains('the screen after wait_for and navigate_to'));
    expect(note, contains('fp upgrade'));
  });

  test('a newer app SDK says to rebuild the server', () {
    final note = protocolNote(3, server: 2)!;
    expect(note, contains('newer than this server'));
    expect(note, contains('fp upgrade'));
  });
}
