import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/feature_store.dart';
import 'package:test/test.dart';

const _edits = [
  {
    'path': 'lib/private.dart',
    'before': 'secret.viewInsets',
    'after': 'secret.viewInsets + MediaQuery.textScalerOf(context)',
  },
];
const _plan = {
  'states': ['keyboardOpen', 'largeText'],
  'designSpec': {
    'composition': [
      {
        'check': 'primaryAction',
        'keys': ['submit'],
      },
    ],
  },
};

Map _review({
  bool passed = false,
  bool incomplete = false,
  String target = 'secret',
  int inset = 249,
}) => {
  'incomplete': incomplete,
  'visual': {
    'states': [
      for (final name in ['keyboardOpen', 'largeText'])
        {
          'name': name,
          'measurements': [
            {'name': name, 'viewport': '360x752', 'deviceInset': inset},
          ],
        },
    ],
    'passed': passed,
    'findings': [
      if (!passed)
        {
          'severity': 'error',
          'location': 'lib/private.dart:7:4',
          'state': 'largeText',
          'kind': 'primaryAction',
          'rule': 2,
          'target': target,
          'viewport': '360x752',
        },
    ],
  },
};

void main() {
  late Directory home;
  late RepairMemory memory;
  late File file;
  setUp(() {
    home = Directory.systemTemp.createTempSync('fp-repair-');
    file = File('${home.path}/repair-counts-v1.json');
    memory = RepairMemory(home);
  });
  tearDown(() => home.deleteSync(recursive: true));

  test(
    'field repairs teach only text plans without storing input or source',
    () {
      final prior = _review();
      final issue = prior['visual']['findings'].single as Map;
      issue['kind'] = 'unlabeled';
      issue['example'] = 'Text field at (30, 40) has no label';
      final edits = [
        {..._edits.single, 'after': "labelText: 'private caption'"},
      ];
      final signals = memory.outcomes(
        prior,
        _review(passed: true),
        edits,
        passed: true,
      );
      expect(signals, {'keyboardOpen+largeText/unlabeled/fieldLabel'});
      memory.save(signals, passed: true);
      expect(memory.recall(_plan), isEmpty);
      expect(
        memory.recall(_plan, textFields: true).single['added'],
        'labelText:',
      );
      expect(file.readAsStringSync(), isNot(contains('private')));
      issue['example'] = 'Button without a label';
      expect(
        memory.outcomes(prior, _review(passed: true), edits, passed: true),
        isEmpty,
      );
    },
  );

  test(
    'general patterns require repeated verification under matching conditions',
    () {
      final prior = _review();
      prior['visual']['findings'].single['kind'] = 'tapTargets';
      final edits = [
        {..._edits.single, 'after': 'minimumSize: size'},
      ];
      final signals = memory.outcomes(
        prior,
        _review(passed: true),
        edits,
        passed: true,
      );
      expect(signals, {'keyboardOpen+largeText/tapTargets/minimumSize'});
      memory.save(signals, passed: true);
      expect(memory.recall(_plan), isEmpty);
      memory.save(signals, passed: true);
      expect(memory.recall(_plan).single['verified'], 2);
      expect(memory.recall({}), isEmpty);
      for (var i = 0; i < 2; i++) memory.save(signals, passed: false);
      expect(memory.recall(_plan), isEmpty);
    },
  );

  test('a different checkpoint or viewport cannot prove a repair', () {
    Map result(String phase, String viewport, {bool passed = false}) {
      final review = _review(passed: passed);
      review['visual']['checkpoints'] = [
        {
          'phase': phase,
          'states': [
            {
              'measurements': [
                {'viewport': viewport},
              ],
            },
          ],
        },
      ];
      return review;
    }

    final original = result('editor', '390x810');
    for (final after in [
      result('list', '390x810', passed: true),
      result('editor', '800x640', passed: true),
    ]) {
      expect(memory.outcomes(original, after, _edits, passed: true), isEmpty);
    }
    expect(
      memory.outcomes(
        original,
        result('editor', '390x810', passed: true),
        _edits,
        passed: true,
      ),
      isNotEmpty,
    );
  });

  test(
    'remembers only new markers for a measured failure and the same conditions',
    () {
      final passed = memory.outcomes(
        _review(),
        _review(passed: true),
        _edits,
        passed: true,
      );
      final failed = memory.outcomes(
        _review(),
        _review(),
        _edits,
        passed: false,
      );
      const key = 'keyboardOpen+largeText/primaryAction/textScaler';
      expect(passed, {key});
      expect(failed, passed);
      memory.save(failed, passed: false);
      expect(memory.recall(_plan), isEmpty);
      memory.save(passed, passed: true);
      expect(jsonDecode(file.readAsStringSync()), {
        key: [1, 1],
      });
      final other = RepairMemory(home);
      expect(other.recall(_plan), [
        {
          'state': 'keyboardOpen+largeText',
          'check': 'primaryAction',
          'added': 'textScalerOf(',
          'verified': 1,
          'persisted': 1,
        },
      ]);
      expect(
        other.recall({
          ..._plan,
          'states': ['largeText'],
        }),
        isEmpty,
      );
      expect(
        other.recall({
          ..._plan,
          'states': ['keyboardOpen'],
        }),
        isEmpty,
      );
      expect(other.recall({'states': _plan['states']}), isEmpty);
    },
  );

  test(
    'no association for another file, incomplete evidence, new failures or changed insets',
    () {
      for (final next in [
        _review(incomplete: true),
        _review(inset: 0),
        _review(target: 'other'),
        _review(passed: true),
      ]) {
        expect(
          memory.outcomes(_review(), next, _edits, passed: false),
          isEmpty,
        );
      }
      for (final edit in [
        {..._edits.single, 'path': 'lib/other.dart'},
        {..._edits.single, 'before': null},
        {..._edits.single, 'after': 'same.viewInsets'},
      ]) {
        expect(
          memory.outcomes(_review(), _review(passed: true), [
            edit,
          ], passed: true),
          isEmpty,
        );
      }
      expect(
        memory.outcomes(
          _review(incomplete: true),
          _review(passed: true),
          _edits,
          passed: true,
        ),
        isEmpty,
      );
      expect(file.existsSync(), isFalse);
    },
  );

  test(
    'rejects foreign names and malformed counters without overwriting them',
    () {
      expect(
        () => memory.save({'current/secret/marker'}, passed: true),
        throwsFormatException,
      );
      for (final value in [
        {
          'current/private/scroll': [1, 0],
        },
        {
          'current/primaryAction/scroll': [1, -1],
        },
        {
          'current/primaryAction/scroll': ['bad', 0],
        },
      ]) {
        final contents = jsonEncode(value);
        file.writeAsStringSync(contents);
        expect(() => memory.recall(_plan), throwsFormatException);
        expect(
          () => memory.save({'current/primaryAction/scroll'}, passed: true),
          throwsFormatException,
        );
        expect(file.readAsStringSync(), contents);
      }
    },
  );
}
