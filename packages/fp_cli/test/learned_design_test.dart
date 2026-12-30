import 'dart:convert';

import 'package:flutterpilot_cli/src/learned_design.dart';
import 'package:flutterpilot_cli/src/visual_review.dart';
import 'package:test/test.dart';

typedef _Json = Map<String, dynamic>;

_Json _row(
  String value, {
  int count = 4,
  String property = 'padding',
  String role = 'List/Item/Padding/Row (light ltr 16.00)',
}) => {
  'role': role,
  'property': property,
  'value': value,
  'count': count,
  'source': 'lib/row.dart:8:3',
  'text': 'private value',
};

_Json _frame(List<_Json> rows, {String size = '390x810'}) => {
  'viewport': size,
  'truncated': false,
  'rows': rows,
};

_Json _result(Object? frames) => {
  'passed': true,
  'incomplete': false,
  'visual': <String, dynamic>{
    'passed': true,
    'findings': <dynamic>[],
    'samples': frames,
  },
};

void main() {
  test(
    'freezes per-width conventions and finds a whole-component regression',
    () {
      final frames = [
        _frame([_row('[15,8,15,8]')]),
        _frame([_row('[24,8,24,8]')], size: '1100x800'),
      ];
      final design = LearnedDesign(frames, enforce: true, viewCount: 2);
      expect(design.unavailable, isNull);
      expect(design.summary['learned'], 2);
      expect(jsonEncode(design.summary), isNot(contains('private value')));
      final changed = _result([
        frames.last,
        _frame([_row('[20,8,20,8]')]),
      ]);
      design.compare(changed);
      expect(changed['passed'], isFalse);
      expect(changed['incomplete'], isFalse);
      final issue = changed['visual']['findings'].single;
      expect(issue['viewport'], '390x810');
      expect(issue['actual'], '[20,8,20,8]');
      expect(issue['expected'], '[15,8,15,8]');
      expect(issue['location'], 'lib/row.dart:8:3');
      expect(issue['peers'], 4);
      expect(jsonEncode(changed), isNot(contains('private value')));
      final repaired = _result(frames);
      design.compare(repaired);
      expect(repaired['passed'], isTrue);
      expect(repaired['visual']['learning']['compared'], 2);
    },
  );

  test(
    'only unanimous repeated values qualify and explicit guidance takes precedence',
    () {
      final frame = _frame([
        _row('[14,8,14,8]'),
        _row('16sp/400', property: 'type'),
        _row('12sp/500', property: 'type', count: 1),
        _row('4dp', property: 'radius', count: 2),
        _row('8dp', property: 'gap', count: 3),
      ]);
      final design = LearnedDesign(
        [frame],
        enforce: true,
        viewCount: 1,
        spec: {
          'fontSizes': [16],
        },
      );
      expect(design.summary['learned'], 2);
      expect(
        LearnedDesign([frame], enforce: true, viewCount: 1).summary['learned'],
        2,
      );
      expect(
        LearnedDesign(
          [frame],
          enforce: true,
          viewCount: 1,
          spec: {
            'spacing': [8, 14],
          },
        ).unavailable,
        isNotNull,
      );
    },
  );

  test(
    'a missing role, absent SDK data, duplicate or partial samples cannot satisfy enforcement',
    () {
      final frame = _frame([_row('8dp', property: 'gap')]);
      final design = LearnedDesign([frame], enforce: true, viewCount: 1);
      for (final after in [
        null,
        [frame, frame],
        [
          {...frame, 'truncated': true},
        ],
        [
          _frame([_row('8dp', property: 'gap', role: 'Other')]),
        ],
        [
          _frame([_row('8dp', property: 'gap')], size: '900x800'),
        ],
        [
          _frame([_row('8dp', property: 'gap', count: 0)]),
        ],
      ]) {
        final evidence = _result(after);
        design.compare(evidence);
        expect(evidence['incomplete'], isTrue);
        expect(evidence['passed'], isFalse);
      }
      expect(
        LearnedDesign([frame, frame], enforce: true, viewCount: 2).unavailable,
        isNotNull,
      );
      expect(
        LearnedDesign(null, enforce: true, viewCount: 1).unavailable,
        isNotNull,
      );
    },
  );

  test('suggestions and state-dependent colors never force an edit', () {
    final original = _frame([
      _row('8dp', property: 'gap'),
      _row('#FF123456', property: 'color'),
    ]);
    for (final enforce in [true, false]) {
      final design = LearnedDesign([original], enforce: enforce, viewCount: 1);
      final changed = _result([
        _frame([
          _row(enforce ? '8dp' : '12dp', property: 'gap'),
          _row('#FF654321', property: 'color'),
        ]),
      ]);
      design.compare(changed);
      expect(changed['passed'], isTrue);
      final items = changed['visual']['findings'] as List;
      expect(items, hasLength(enforce ? 1 : 2));
      expect(items.every((row) => row['severity'] == 'advisory'), isTrue);
    }
  });

  test('plan mode is validated before edits', () {
    for (final mode in ['enforce', 'suggest', 'off']) {
      validateVisualReview({'learn': mode});
    }
    for (final invalid in [true, 'yes', null, {}]) {
      expect(
        () => validateVisualReview({'learn': invalid}),
        throwsFormatException,
      );
    }
  });
}
