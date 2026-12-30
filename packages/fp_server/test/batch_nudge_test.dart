import 'package:fp_server/src/batch_nudge.dart';
import 'package:test/test.dart';

void main() {
  test('suggests one bundled screenshot only for repeated plain pairs', () {
    final nudge = BatchNudge();
    String? pair({
      Map action = const {},
      Map shot = const {},
      bool failed = false,
    }) {
      nudge.after('execute_action_chain', args: action, isError: failed);
      return nudge.after('capture_screenshot', args: shot, isError: false);
    }

    expect(pair(), isNull);
    expect(pair(action: {'screenshot': true}), isNull);
    expect(pair(shot: {'key': 'crop'}), isNull);
    expect(pair(failed: true), isNull);
    expect(pair(), contains('execute_action_chain(..., screenshot: true)'));
    expect(pair(), isNull);
  });

  test('the third single step in a row gets the tip, once', () {
    final nudge = BatchNudge();
    expect(nudge.after('tap_widget', isError: false), isNull);
    expect(nudge.after('wait_for', isError: false), isNull);
    final tip = nudge.after('tap_widget', isError: false);
    expect(tip, contains('3 single steps in a row'));
    expect(tip, contains('execute_action_chain'));
    expect(nudge.after('tap_widget', isError: false), isNull);
  });

  test('looking at the app or batching ends the run', () {
    final nudge = BatchNudge();
    nudge.after('tap_widget', isError: false);
    nudge.after('tap_widget', isError: false);
    expect(nudge.after('capture_screenshot', isError: false), isNull);
    expect(nudge.after('tap_widget', isError: false), isNull);
    nudge.after('tap_widget', isError: false);
    expect(nudge.after('execute_action_chain', isError: false), isNull);
    expect(nudge.after('tap_widget', isError: false), isNull);
  });

  test('a failed step ends the run', () {
    final nudge = BatchNudge();
    nudge.after('tap_widget', isError: false);
    nudge.after('tap_widget', isError: false);
    expect(nudge.after('tap_widget', isError: true), isNull);
    expect(nudge.after('tap_widget', isError: false), isNull);
  });

  test('a long run is reminded again, not on every call', () {
    final nudge = BatchNudge();
    final tips = [
      for (var i = 1; i <= 30; i++)
        if (nudge.after('tap_widget', isError: false) != null) i,
    ];
    expect(tips, [3, 15, 27]);
  });
}
