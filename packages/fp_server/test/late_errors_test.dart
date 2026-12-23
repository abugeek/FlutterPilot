import 'package:fp_server/src/late_errors.dart';
import 'package:test/test.dart';

void main() {
  const thrown = 'Bad state: sync failed\n#0 main';

  test('an error thrown after a response is on the next one, once', () {
    final late = LateErrors();
    expect(late.after('tap_widget', 'Tapped "Save".'), isNull);
    late.add(thrown);
    expect(
      late.after('get_widget_tree', 'Column'),
      allOf(contains('1 error after'), contains('Bad state: sync failed')),
    );
    expect(late.after('get_widget_tree', 'Column'), isNull);
  });

  test('an error the response reports itself is not said twice', () {
    const said = '⚠️ 1 new error(s): Bad state: sync failed';
    // The event before the response, and just after it.
    final before = LateErrors()..add(thrown);
    expect(before.after('tap_widget', said), isNull);
    final after = LateErrors()..after('tap_widget', said);
    after.add(thrown);
    expect(after.after('get_widget_tree', 'Column'), isNull);
  });

  test('get_errors and a reload settle it', () {
    for (final tool in ['get_errors', 'hot_reload', 'launch_app']) {
      final late = LateErrors()..add(thrown);
      expect(late.after(tool, 'No errors.'), isNull);
      expect(late.after('tap_widget', 'Tapped.'), isNull);
    }
  });

  test('credentials in the message are masked', () {
    final late = LateErrors()..add('Exception: login?token=abc123 failed');
    expect(
      late.after('tap_widget', 'Tapped.'),
      allOf(contains('<redacted>'), isNot(contains('abc123'))),
    );
  });
}
