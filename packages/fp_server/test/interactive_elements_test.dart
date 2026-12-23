import 'dart:convert';

import 'package:fp_server/src/interactive_elements.dart';
import 'package:test/test.dart';

void main() {
  final controls = [
    for (var i = 0; i < 8; i++)
      {
        'type': 'Checkbox',
        'key': 'row_$i',
        'text': 'Task $i',
        'state': 'unchecked',
        'source': 'lib/tasks.dart:45',
        'bounds': {'x': 10, 'y': i * 48},
      },
    {'type': 'ListTile', 'text': 'Task 3'},
  ];

  test('type and text filters see middle rows before collapse', () {
    final memory = InteractiveElements();
    final row = jsonDecode(
      memory.render(controls, types: ['checkbox'], query: 'TASK 3'),
    );
    expect(row['elements'], [controls[3]]);
    expect(row['matched'], 1);
    expect(row['total'], 9);
    expect(row.containsKey('collapsed'), isFalse);
    expect(
      jsonDecode(memory.render(controls, types: ['TextField']))['count'],
      0,
    );
    final grouped = jsonDecode(memory.render(controls));
    expect(grouped['matched'], 9);
    expect(grouped['elements'][2]['collapsedCount'], 5);
    expect(
      jsonDecode(memory.render(controls, collapse: false))['elements'],
      controls,
    );
  });

  test(
    'compact retains targets, state and validation without altering input',
    () {
      final memory = InteractiveElements();
      final row = {
        ...controls.first,
        'fieldError': 'Required',
        'scrollClipped': true,
      };
      final compact = jsonDecode(memory.render([row], compact: true));
      expect(compact['elements'].single, {
        'key': 'row_0',
        'text': 'Task 0',
        'type': 'Checkbox',
        'state': 'unchecked',
        'fieldError': 'Required',
        'scrollClipped': true,
      });
      expect(row, contains('bounds'));
      expect(row, contains('source'));
    },
  );

  test(
    'diff is opt-in, exact before collapse, and scoped to one request shape',
    () {
      final memory = InteractiveElements();
      final first = memory.render(controls, diff: true);
      expect(jsonDecode(first), contains('elements'));
      final same = memory.render(controls, diff: true);
      expect(jsonDecode(same), {'unchanged': true, 'count': 9});
      expect(memory.render(controls), first);
      final changed = [...controls]..[3] = {...controls[3], 'state': 'checked'};
      expect(
        jsonDecode(memory.render(changed, diff: true)),
        contains('elements'),
      );
      expect(memory.render(changed, diff: true), same);
      expect(memory.render(changed, diff: true, compact: true), isNot(same));
      expect(memory.render(changed, diff: true, collapse: false), isNot(same));
      expect(
        memory.render(changed.reversed.toList(), diff: true, collapse: false),
        isNot(same),
      );
      memory.reset();
      expect(
        memory.render(changed.reversed.toList(), diff: true, collapse: false),
        isNot(same),
      );
    },
  );

  test(
    'oversize snapshots invalidate the previous read and are never reused',
    () {
      final memory = InteractiveElements();
      final big = [
        {'text': 'a' * (128 * 1024)},
      ];
      memory.render(controls);
      memory.render(big);
      expect(jsonDecode(memory.render(big, diff: true)), contains('elements'));
      expect(
        jsonDecode(memory.render(controls, diff: true)),
        contains('elements'),
      );
    },
  );
}
