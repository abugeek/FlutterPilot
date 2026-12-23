import 'package:fp_server/src/error_details.dart';
import 'package:test/test.dart';

void main() {
  test('a tree-walk stack keeps the message and the first own frames', () {
    final details = [
      'Null check operator used on a null value',
      '#0      _ViewportElement.visit (package:flutter/src/widgets/viewport.dart:353:39)',
      '#1      Iterable.forEach (dart:core/iterable.dart:366:23)',
      for (var i = 2; i < 500; i++)
        '#$i      audit.visit (package:fp_sdk/src/audit.dart:$i:15)',
      '',
    ].join('\n');
    final short = shortErrorDetails(details);
    expect(short, startsWith('Null check operator used on a null value\n#2 '));
    expect(
      short,
      endsWith(
        '#6      audit.visit (package:fp_sdk/src/audit.dart:6:15)\n(495 more stack frames)',
      ),
    );
  });

  test('a plain message is unchanged', () {
    const message = 'ASSERTION FAILED: text "Hi #1" not visible\nTappable: "A"';
    expect(shortErrorDetails(message), message);
  });
}
