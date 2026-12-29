import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/verification.dart';
import 'package:test/test.dart';

void main() {
  Verification start() => Verification('Login', [
    'A wrong password shows an error',
    'A right password opens Home',
    'The password is never shown',
  ]);

  test('a pass needs a passing check; driving alone is not verified', () {
    final v = start();
    v.current = v.criteria[0];
    v.record(
      'enter_text',
      {'target': 'Password', 'text': 'hunter2'},
      'Typed "•••••••" into "Password".',
      isError: false,
    );
    v.record(
      'assert_widget',
      {'text': 'Wrong password'},
      '{"status":"passed","text":"Wrong password"}',
      isError: false,
    );
    v.current = v.criteria[1];
    v.record(
      'tap_widget',
      {'key': 'Log in'},
      'Widget tapped "Log in".',
      isError: false,
    );
    // Reads are not evidence.
    v.record('get_widget_tree', {}, 'Home…', isError: false);

    expect(v.criteria[0].verdict, Verdict.pass);
    expect(v.criteria[1].verdict, Verdict.unverified);
    expect(v.criteria[1].steps, hasLength(1));
    expect(v.criteria[2].verdict, Verdict.unverified);
    expect(v.headline, 'INCOMPLETE: 1 of 3 criteria passed, 2 not verified');

    final md = v.toMarkdown(app: 'on macos');
    expect(md, contains('| 1 | A wrong password shows an error | ✅ PASS |'));
    expect(md, contains('✔ `assert_widget` (text: "Wrong password") → passed'));
    // An action shows its response (masked), never what was typed.
    expect(md, isNot(contains('hunter2')));
    expect(md, contains('Nothing was done or checked for it.'));
  });

  test('a check reads its pass from the structured result, not the text', () {
    final v = start();
    v.current = v.criteria[0];
    // The text says nothing about passing: the structured result does.
    v.record(
      'assert_widget',
      {'text': 'Wrong password'},
      'Checked.',
      isError: false,
      structured: const {'passed': true, 'check': 'text'},
    );
    expect(v.criteria[0].verdict, Verdict.pass);
    expect(
      v.toMarkdown(),
      contains('✔ `assert_widget` (text: "Wrong password") → passed'),
    );
    // The text-and-no-structured-content path is unchanged.
    final t = start();
    t.current = t.criteria[0];
    t.record(
      'assert_widget',
      {'text': 'Wrong password'},
      '{"status":"passed","text":"Wrong password"}',
      isError: false,
    );
    expect(t.toMarkdown(), contains('→ passed'));
  });

  test('settling and capturing a baseline never prove a criterion', () {
    final v = start();
    final c = v.current = v.criteria.first;
    v.record('wait_for', {'frames': 2}, 'Pumped 2 frames.', isError: false);
    v.record(
      'wait_for',
      {'animations': true},
      'Animations settled.',
      isError: false,
      structured: {'condition': 'animations', 'met': true},
    );
    v.record(
      'compare_screenshot',
      {'name': 'login', 'save': 'true'},
      'Baseline saved.',
      isError: false,
    );
    v.record(
      'compare_screenshot',
      {'comparePrevious': true},
      'First frame.',
      isError: false,
      structured: {'passed': true, 'baselineCaptured': true},
    );
    expect(c.verdict, Verdict.unverified);
    expect(c.steps, hasLength(4));
    expect(c.steps.every((step) => !step.isCheck), isTrue);
    v.record(
      'compare_screenshot',
      {'comparePrevious': true},
      'No visual change.',
      isError: false,
      structured: {'passed': true, 'diffPercent': 0.0},
    );
    expect(c.verdict, Verdict.pass);
    expect(c.reason, '1 check(s) passed, no errors.');
  });

  test('standalone predicates and chain predicates still count', () {
    final v = start();
    final c = v.current = v.criteria.first;
    for (final args in [
      {'key': 'Log in', 'gone': true},
      {'route': '/home'},
      {
        'anyOf': ['Welcome', 'Hello'],
      },
      {'state': 'auth', 'expectedValue': 'signed in'},
    ]) {
      c.reset();
      v.record('wait_for', args, 'ok', isError: false);
      expect(c.verdict, Verdict.pass);
    }
    v.record(
      'wait_for',
      {'key': 'Home'},
      'Timeout.',
      isError: false,
      structured: {'condition': 'key', 'met': false},
    );
    expect(c.verdict, Verdict.fail);
    c.reset();
    v.record(
      'assert_widget',
      {'text': 'Home'},
      'Check failed.',
      isError: false,
      structured: {'passed': false},
    );
    expect(c.verdict, Verdict.fail);
  });

  test(
    'invalid inline assertions are refused before touching an app',
    () async {
      final server = FlutterPilotServer(vmServiceUri: 'ws://localhost:8888');
      Future<void> refused(Map<String, dynamic> args, String expected) async {
        final result = await server.callToolForTest('verify_feature', args);
        expect(result.isError, isTrue);
        expect(result.structuredContent?['status'], 'refused');
        expect(result.structuredContent?['reason'], contains(expected));
      }

      const valid = {'text': 'Home'};
      await refused({'assert': valid}, 'criterion');
      await refused({'criterion': 1, 'assert': {}}, 'what to check');
      await refused({
        'criterion': 1,
        'assert': {'key': 'X', 'type': 'Y'},
      }, 'type and count together');
      await refused({
        'criteria': ['a'],
        'asserts': [],
      }, 'one entry');
      await refused({
        'criteria': ['a'],
        'asserts': [valid, valid],
      }, 'one entry');
      await refused({
        'criteria': ['a', ' '],
        'asserts': [valid, valid],
      }, 'non-empty');
      for (final invalid in [
        {'key': ''},
        {'type': 'Text'},
        {'type': 'Text', 'count': -1},
        {'enabled': true},
        {'text': 'X', 'exact': 'maybe'},
        {'key': 'X', 'deviceId': 'A'},
        {'unknown': true},
        {
          'asserts': [valid, {}],
        },
      ]) {
        await refused({
          'criteria': ['a', 'b'],
          'asserts': [valid, invalid],
          'scenario': 'must_not_load',
        }, 'asserts[1]');
      }
    },
  );

  test('a failed check fails it, naming a failed action before it', () {
    final v = start();
    v.current = v.criteria[1];
    v.record(
      'enter_text',
      {'target': 'Pasword'},
      '[extensionError] Widget not found matching: "Pasword".\nHINT: …',
      isError: true,
    );
    v.record(
      'wait_for',
      {'key': 'Home', 'timeoutMs': 5000},
      '[extensionError] Timeout: "Home" did not appear',
      isError: true,
    );
    final c = v.criteria[1];
    expect(c.verdict, Verdict.fail);
    expect(
      c.reason,
      'Check failed: `wait_for` (key: "Home") → Timeout: "Home" did not '
      'appear. Before it `enter_text` failed: Widget not found matching: '
      '"Pasword".',
    );
    expect(v.headline, startsWith('FAILED: 0 of 3 criteria passed, 1 failed'));

    // Picking it again starts over.
    c.reset();
    expect(c.verdict, Verdict.unverified);
  });

  test('app errors fail a criterion; layout warnings do not', () {
    final v = start();
    final c = v.criteria[0];
    v.current = c;
    v.record('assert_widget', {'text': 'x'}, 'passed', isError: false);
    c.warnings.add('A RenderFlex overflowed by 12 pixels on the right.');
    expect(c.verdict, Verdict.pass);
    c.errors.add('Null check operator used on a null value');
    expect(c.verdict, Verdict.fail);
    expect(c.reason, 'The app threw 1 error(s) meanwhile.');
  });

  test('a long request list is cut, counting the failures in the rest', () {
    final v = start();
    final c = v.criteria[0]..steps.clear();
    for (var i = 0; i < 20; i++) {
      c.requests.add('GET https://x/item/$i → ${i == 18 ? 500 : 200}');
    }
    final md = v.toMarkdown();
    expect(md, contains('- GET https://x/item/14 → 200'));
    expect(md, isNot(contains('item/15 ')));
    expect(md, contains('- … and 5 more (1 of them failed)'));
  });
}
