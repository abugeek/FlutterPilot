import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/interaction_manager.dart';

void main() {
  test('an edit shortcut requires exact pairs throughout the batch', () {
    const edit = {'action': 'enter_text', 'target': 'm', 'text': '1500'};
    const check = {
      'action': 'assert_widget',
      'target': 'km',
      'text': '1.5',
      'exact': 'true',
    };
    expect(InteractionManager.exactEditPairs([edit, check]), isTrue);
    expect(
      InteractionManager.exactEditPairs([edit, check, edit, check]),
      isTrue,
    );
    for (final bad in [
      [],
      [edit],
      [edit, check, edit],
      [
        edit,
        {...check, 'exact': false},
        edit,
        check,
      ],
      [
        edit,
        check,
        {'action': 'tap_widget'},
        check,
      ],
      [
        edit,
        check,
        edit,
        {'action': 'assert_widget', 'exact': true},
      ],
    ]) {
      expect(InteractionManager.exactEditPairs(bad), isFalse);
    }
  });
  testWidgets('polls on a pending frame and still wakes if it never comes', (
    tester,
  ) async {
    const poll = Duration(milliseconds: 50);
    await tester.pumpWidget(const SizedBox());
    tester.binding.scheduleFrame();
    var done = false;
    InteractionManager.nextFrameOrPoll(poll).then((_) => done = true);
    await tester.pump(const Duration(milliseconds: 5));
    expect(done, isTrue);

    tester.binding.scheduleFrame();
    done = false;
    InteractionManager.nextFrameOrPoll(poll).then((_) => done = true);
    await tester.binding.delayed(poll);
    expect(done, isTrue);
    await tester.pump();
  });

  // A slow CI simulator took over 150 ms for two frames: the wait gave up
  // first and the response read the screen before the change.
  testWidgets('waits for two frames even when they are slow', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('x')));
    var done = false;
    InteractionManager.waitForTwoFrames().then((_) => done = true);

    await tester.pump(const Duration(milliseconds: 200));
    expect(done, isFalse, reason: 'one frame is not enough');
    await tester.pump(const Duration(milliseconds: 200));
    expect(done, isTrue);
  });

  testWidgets('gives up when no frame comes', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('x')));
    var done = false;
    InteractionManager.waitForTwoFrames(
      timeout: const Duration(milliseconds: 300),
    ).then((_) => done = true);
    // Time passes without frames.
    await tester.binding.delayed(const Duration(milliseconds: 400));
    expect(done, isTrue);
  });
}
