import 'package:fp_server/src/screen_memory.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime(2026, 10, 11, 9);
  final screen = ['All', 'Open', 'Done', 'Buy milk', 'Call Sam', 'Settings'];

  test('the first response lists the elements', () {
    expect(
      ScreenMemory().tappable(['Save', 'Cancel'], 2, at: t0),
      'Tappable now (2): "Save", "Cancel"',
    );
  });

  test('an unchanged screen is not listed again', () {
    final memory = ScreenMemory()..tappable(screen, 6, at: t0);
    expect(
      memory.tappable(screen, 6, at: t0),
      'Tappable now (6): same labels as last listed.',
    );
  });

  test('a small change is said as a difference', () {
    final memory = ScreenMemory()..tappable(screen, 6, at: t0);
    expect(
      memory.tappable(
        ['All', 'Open', 'Done', 'Buy milk', 'Settings', 'Undo'],
        6,
        at: t0,
      ),
      'Tappable now (6): labels as last listed, plus "Undo", '
      'without "Call Sam".',
    );
  });

  test('consecutive deltas refer to the last list the caller saw', () {
    final memory = ScreenMemory()..tappable(screen, 6, at: t0);
    final first = [...screen, 'Undo'];
    memory.tappable(first, 7, at: t0);
    final next = memory.tappable([...first, 'Redo'], 8, at: t0);
    expect(next, contains('plus "Undo", "Redo"'));
  });

  test('reordered and partial lists do not promise the same controls', () {
    final memory = ScreenMemory()..tappable(screen, 6, at: t0);
    final reversed = screen.reversed.toList();
    expect(
      memory.tappable(reversed, 6, at: t0),
      contains('"Settings", "Call Sam"'),
    );
    memory.tappable(reversed, 20, at: t0);
    expect(memory.tappable(reversed, 20, at: t0), contains('6 shown labels'));
  });

  test('another screen is listed in full', () {
    final memory = ScreenMemory()..tappable(screen, 6, at: t0);
    expect(
      memory.tappable(['Title', 'Save'], 2, at: t0),
      'Tappable now (2): "Title", "Save"',
    );
  });

  test('the full list comes back every fourth time and after two minutes', () {
    final memory = ScreenMemory();
    final lines = [
      for (var i = 0; i < 6; i++) memory.tappable(screen, 6, at: t0),
    ];
    expect(
      [for (final l in lines) l.contains('"All"')],
      [true, false, false, false, true, false],
    );
    expect(
      memory.tappable(screen, 6, at: t0.add(const Duration(minutes: 3))),
      contains('"All"'),
    );
  });

  test('more elements below the shown ones is a change', () {
    final memory = ScreenMemory()..tappable(screen, 6, at: t0);
    expect(memory.tappable(screen, 9, at: t0), contains('+3 more'));
  });

  test('long rows are counted without inventing a truncated selector', () {
    final memory = ScreenMemory();
    final row = 'Article ' * 100;
    expect(
      memory.tappable(['Save', row, 'Open'], 3),
      'Tappable now (3): "Save", "Open" (+1 more: get_interactive_elements)',
    );
    expect(memory.tappable([row], 1), contains('see get_interactive_elements'));
    expect(memory.tappable(['Save'], 1), contains('"Save"'));
  });

  test('many medium-sized rows cannot crowd out a short trailing tab', () {
    final rows = List.generate(24, (i) => 'Task $i: ${'a' * 50}');
    final line = ScreenMemory().tappable([...rows, 'Done'], 25);
    expect(line, contains('"Done"'));
    expect(line, contains('+19 more'));
    expect(line.length, lessThan(400));
  });

  test('a cut list says how many more and where to see them', () {
    expect(
      ScreenMemory().tappable(['A', 'B'], 30),
      'Tappable now (30): "A", "B" (+28 more: get_interactive_elements)',
    );
    expect(ScreenMemory().tappable(['A'], 1), 'Tappable now (1): "A"');
  });
}
