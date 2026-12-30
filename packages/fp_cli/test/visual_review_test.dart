import 'dart:convert';

import 'package:flutterpilot_cli/src/visual_review.dart';
import 'package:test/test.dart';

typedef _Json = Map<String, dynamic>;

_Json _audit({
  int audited = 1,
  _Json counts = const {},
  _Json facts = const {},
}) => {
  'ok': true,
  'result': {
    'requested': 0,
    'visited': 0,
    'audited': audited,
    'failed': 0,
    'skipped': 0,
    'restored': true,
    'incomplete': false,
    'loading': false,
    'status': 'ok',
    'findings': {
      'overflows': 0,
      'tapTargets': 0,
      'unlabeled': 0,
      'lowContrast': 0,
      'readingOrderJumps': 0,
      'designMismatches': 0,
      ...counts,
    },
    ...facts,
  },
};

_Json _inspection(String key) => {
  'widget': {
    'key': key,
    'type': 'Container',
    'bounds': {'x': 2, 'y': 50, 'w': 120, 'h': 56},
  },
  'source': {'loc': 'lib/$key.dart:42:9'},
  'layout': ['SizedBox  120.2×56  w=120.2 · h=56'],
  'style': <String, dynamic>{
    'text': [
      {
        'text': 'private value $key',
        'size': 16,
        'weight': 500,
        'color': '#112233',
      },
    ],
    'padding': [
      {
        'ltrb': [16, 8, 16, 8],
        'box': '120x56',
      },
    ],
    'boxes': [
      {'color': '#FF00FF', 'radius': 12},
    ],
  },
};

_Json _pair({String target = 'draft', List<String>? checks}) => {
  'target': target,
  'reference': 'existing',
  'checks': ?checks,
};

class _Screen {
  _Json audit = _audit();
  bool visible = true;
  final calls = <String>[];
  final arguments = <_Json>[];
  final overrides = <String, _Json>{};

  Future<_Json> call(String tool, _Json args) async {
    calls.add(tool);
    arguments.add(args);
    switch (tool) {
      case 'audit_screen_health':
        return audit;
      case 'assert_widget':
        final n = args['asserts'].length;
        return {
          'ok': visible,
          'result': {
            'check': 'batch',
            'passed': visible,
            'passedCount': visible ? n : 0,
            'total': n,
          },
        };
      case 'inspect_widget':
        final key = args['key'];
        return overrides[key] ??
            {'ok': true, 'text': jsonEncode(_inspection(key))};
      default:
        throw StateError('Unexpected tool $tool');
    }
  }
}

_Json _sample(String name, {int keyboard = 0, String view = '360x752'}) => {
  'name': name,
  'viewport': view,
  'scale': name == 'largeText' ? 2 : 1,
  'inset': name == 'simulatedKeyboard' ? 251 : keyboard,
  'deviceInset': keyboard,
};

void main() {
  test(
    'only complete style subsets at large text carry a local comparison proof',
    () async {
      const a = 'aaaaaaaaaaaaaaaa', b = 'bbbbbbbbbbbbbbbb';
      Future<_Json> assess(List sites, {int count = 2}) => visualReview(
        {
          'preview': false,
          'states': ['largeText'],
        },
        (tool, args) async {
          final name = args['condition'] as String;
          return _audit(
            counts: {'outsideScheme': name == 'current' ? 3 : count},
            facts: {
              'conditions': [
                {
                  ..._sample(name),
                  'anchorVisible': true,
                  'styleSites': {
                    'outsideScheme': name == 'current' ? [a, a, b] : sites,
                  },
                },
              ],
            },
          );
        },
        anchor: 'settings',
      );
      for (final list in [
        [a, b],
        [a, a],
        [b, b],
        [a, 'bad'],
        [a],
        ['cccccccccccccccc', a],
      ]) {
        final result = await assess(list);
        expect(result['passed'], isTrue);
        final id = result['states'].last['sharedStyles']?['outsideScheme'];
        expect(
          id != null,
          list.length == 2 &&
              list.first == a &&
              (list.last == a || list.last == b),
        );
        expect(jsonEncode(result), isNot(contains(a)));
      }
      final empty = await assess([], count: 0);
      expect(
        empty['states'].last['sharedStyles']['outsideScheme'],
        hasLength(16),
      );
    },
  );
  test('grid hints include measurements and respect failOn', () async {
    final screen = _Screen()
      ..audit = _audit(
        counts: {'gridAlignment': 1, 'gridSpace': 1},
        facts: {
          'layoutHints': [
            {
              'kind': 'gridSpace',
              'source': 'lib/grid.dart:23:4',
              'viewport': '360x752',
              'details': 'Try 144dp rows.',
            },
          ],
        },
      );
    final result = await visualReview({}, screen.call);
    expect(result['passed'], true);
    expect(result['findings'], hasLength(2));
    expect(result['findings'].last['example'], contains('144dp'));
    expect(result['findings'].last['location'], 'lib/grid.dart:23:4');
    final strict = await visualReview({
      'failOn': ['gridAlignment'],
    }, screen.call);
    expect(strict['passed'], false);
    expect(strict['findings'].first['kind'], 'gridAlignment');
  });
  test(
    'panel hints share a single audit and can block independently',
    () async {
      const kinds = ['panelGutters', 'panelAlignment', 'nestedPanels'];
      final screen = _Screen()
        ..audit = _audit(
          counts: {for (final kind in kinds) kind: 1},
          facts: {
            'layoutHints': [
              for (final kind in kinds)
                {
                  'kind': kind,
                  'source': 'lib/settings.dart:42:3',
                  'viewport': '411x923',
                  'details': '3 rows use 267 of 411dp.',
                },
            ],
          },
        );
      final result = await visualReview({}, screen.call);
      expect(result['passed'], isTrue);
      expect(screen.calls, ['audit_screen_health']);
      expect(result['findings'], hasLength(3));
      for (final finding in result['findings']) {
        expect(finding['severity'], 'advisory');
        expect(finding['example'], contains('267 of 411dp'));
        expect(finding['location'], 'lib/settings.dart:42:3');
      }
      for (final kind in kinds) {
        final strict = await visualReview({
          'failOn': [kind],
        }, screen.call);
        expect(strict['passed'], isFalse);
        final errors = (strict['findings'] as List).where(
          (f) => f['severity'] == 'error',
        );
        expect(errors.single['kind'], kind);
      }
    },
  );
  test('list suggestions are advisory unless explicitly required', () async {
    final screen = _Screen()
      ..audit = _audit(counts: {'cardStack': 1, 'rowAlignment': 1});
    final result = await visualReview({}, screen.call);
    expect(result['passed'], true);
    expect(result['findings'], hasLength(2));
    final strict = await visualReview({
      'failOn': ['rowAlignment'],
    }, screen.call);
    expect(strict['passed'], false);
    final error = (strict['findings'] as List).singleWhere(
      (f) => f['severity'] == 'error',
    );
    expect(error['kind'], 'rowAlignment');
  });
  test(
    'compact reports retain measured examples without extra calls',
    () async {
      final screen = _Screen()
        ..audit = _audit(
          counts: {
            'textHeight': 2,
            'smallNavigation': 1,
            'narrowText': 1,
            'fieldAlignment': 1,
          },
          facts: {
            'layoutHints': [
              null,
              {
                'kind': 'fieldAlignment',
                'viewport': '390x810',
                'source': '/private/lib/example.dart:12:1',
                'details': 'bad',
              },
              {
                'kind': 'textHeight',
                'viewport': '390x810',
                'source': 'lib/tile.dart:294:22',
                'details': '84dp in 47dp "private"',
              },
            ],
          },
        );
      final review = await visualReview({}, screen.call);
      expect(review['passed'], isTrue);
      final findings = review['findings'] as List;
      expect(findings, hasLength(4));
      expect(findings.every((f) => f['severity'] == 'advisory'), isTrue);
      final cut = findings.firstWhere((f) => f['kind'] == 'textHeight');
      expect(cut['location'], 'lib/tile.dart:294:22');
      expect(cut['example'], contains('390x810'));
      expect(cut['example'], contains('84dp in 47dp'));
      expect(jsonEncode(findings), isNot(contains('private')));
      expect(screen.calls, ['audit_screen_health']);
    },
  );
  for (final (pattern, hint) in [
    ('summaryRows', 'summaryDrift'),
    ('sectionStack', 'sectionSpacing'),
  ]) {
    test(
      '$hint is advisory by default and $pattern identifies the failing keys',
      () async {
        final screen = _Screen()..audit = _audit(counts: {hint: 1});
        final advice = await visualReview({}, screen.call);
        expect(advice['passed'], isTrue);
        expect(advice['findings'].single['severity'], 'advisory');

        const keys = ['l1', 'n1', 'l2', 'n2', 'l3', 'n3'];
        Map<String, dynamic> plan(List ids) => {
          'designSpec': {
            'composition': [
              {'check': pattern, 'keys': ids},
            ],
          },
        };
        for (final ids in [
          keys.take(pattern == 'summaryRows' ? 4 : 2).toList(),
          keys.take(5).toList(),
          [...keys, 'z', 'l1'],
        ]) {
          await expectLater(
            visualReview(plan(ids), screen.call),
            throwsFormatException,
          );
        }
        expect(screen.calls, hasLength(1));
        expect(selectedPatterns(plan(keys)).keys, [pattern]);
        final strict = await visualReview({
          'failOn': [hint],
        }, screen.call);
        expect(strict['passed'], isFalse);
        expect(strict['findings'].single['kind'], hint);
        expect(screen.calls, hasLength(2));
        for (final index in [1, 0, -1, 6, null]) {
          screen.audit = _audit(
            counts: {'compositionErrors': 1},
            facts: {
              'composition': [
                {
                  'rule': 1,
                  'check': pattern,
                  'viewport': '390x810',
                  'passed': false,
                  'targetIndex': index,
                  'referenceIndex': 0,
                  'actual': 'Column misalignment',
                  'expected': '8dp clearance',
                  'source': 'lib/stats.dart:1:2',
                  'reference': 'lib/stats.dart:1:1',
                },
              ],
            },
          );
          final result = await visualReview(plan(keys), screen.call);
          expect(result['passed'], isFalse);
          expect(result['incomplete'], index != 1);
          if (index == 1) {
            final finding = result['findings'].single;
            expect(finding['target'], 'n1');
            expect(finding['reference'], 'l1');
            expect(finding['location'], 'lib/stats.dart:1:2');
          }
        }
      },
    );
  }
  test(
    'captures three labelled screens, learns on the first only and attributes errors',
    () async {
      final calls = <_Json>[];
      final result = await visualReview(
        {
          'states': ['largeText', 'simulatedKeyboard'],
        },
        (tool, p) async {
          expect(tool, 'audit_screen_health');
          calls.add(p);
          final name = p['condition'] as String;
          return {
            ..._audit(
              facts: {
                'conditions': [_sample(name)],
              },
              counts: {'overflows': name == 'largeText' ? 1 : 0},
            ),
            'artifacts': [
              {'id': '$name.png', 'bytes': 650, 'path': 'private'},
            ],
          };
        },
        learn: true,
      );
      expect(calls.map((p) => p['condition']), [
        'current',
        'largeText',
        'simulatedKeyboard',
      ]);
      expect(calls.map((p) => p['preview']), everyElement(true));
      expect(calls.map((p) => p['conventions']), [true, null, null]);
      expect(result['incomplete'], isFalse);
      expect(result['passed'], isFalse);
      expect(result['findings'].single['state'], 'largeText');
      expect(result['artifacts'][1], {
        'id': 'largeText.png',
        'state': 'largeText',
        'viewport': '360x752',
        'bytes': 650,
      });
    },
  );

  test(
    'keyboardOpen needs a real stable inset even with preview disabled',
    () async {
      for (final pair in [(249, 249), (0, 0), (249, 0), (249, 250)]) {
        final result = await visualReview(
          {
            'states': ['largeText', 'keyboardOpen'],
            'preview': false,
          },
          (tool, p) async {
            final name = p['condition'] as String;
            return _audit(
              facts: {
                'conditions': [
                  _sample(
                    name,
                    keyboard: name == 'keyboardOpen' ? pair.$1 : pair.$2,
                  ),
                ],
              },
            );
          },
        );
        final ok = pair == (249, 249);
        expect(result['passed'], ok);
        expect(result['incomplete'], !ok);
        expect(result['artifacts'], isEmpty);
        expect(result['states'].first['name'], 'keyboardOpen');
      }
    },
  );

  test('bad state combinations fail before any tool runs', () async {
    final screen = _Screen();
    for (final spec in <_Json>[
      {'states': []},
      {
        'states': ['current'],
      },
      {
        'states': ['largeText', 'largeText'],
      },
      {
        'states': ['keyboardOpen', 'simulatedKeyboard'],
      },
      {
        'states': ['keyboardOpen'],
        'viewports': ['phone'],
      },
      {
        'states': ['simulatedKeyboard', 'largeText'],
        'viewports': ['phone', 'tablet'],
      },
    ]) {
      await expectLater(visualReview(spec, screen.call), throwsFormatException);
    }
    expect(screen.calls, isEmpty);
  });

  test(
    'missing proof or restoration stops the review before subsequent calls',
    () async {
      for (final f in <_Json>[
        {},
        {
          'conditions': [_sample('current')],
          'restored': false,
        },
        {
          'conditions': [_sample('current', view: '390x810')],
        },
        {
          'conditions': [_sample('current'), _sample('current')],
        },
      ]) {
        final screen = _Screen()..audit = _audit(facts: f);
        final result = await visualReview({
          'states': ['largeText'],
          'viewports': ['360x752'],
          'preview': false,
          'pairs': [_pair()],
        }, screen.call);
        expect(result['incomplete'], isTrue);
        expect(screen.calls, ['audit_screen_health']);
      }
    },
  );

  test(
    'bad scale, duplicate or missing previews cannot satisfy a second review',
    () async {
      for (final mode in ['scale', 'reused', 'missing', 'extra']) {
        final result = await visualReview(
          {
            'states': ['largeText'],
          },
          (tool, p) async {
            final name = p['condition'] as String;
            final second = name == 'largeText';
            return {
              ..._audit(
                facts: {
                  'conditions': [
                    {..._sample(name), if (mode == 'scale') 'scale': 1},
                  ],
                },
              ),
              'artifacts': [
                if (!second || mode != 'missing')
                  mode == 'reused' ? 'same.png' : '$name.png',
                if (second && mode == 'extra') '$name.png',
              ],
            };
          },
        );
        expect(result['incomplete'], isTrue, reason: mode);
      }
    },
  );

  test(
    'two actual viewports by two scales yield four previews in order',
    () async {
      final result = await visualReview(
        {
          'states': ['largeText'],
          'viewports': ['phone', '1180x800'],
        },
        (tool, p) async {
          final name = p['condition'] as String;
          return {
            ..._audit(
              audited: 2,
              facts: {
                'conditions': [
                  _sample(name, view: '390x844'),
                  _sample(name, view: '1180x800'),
                ],
              },
            ),
            'artifacts': ['$name-a.png', '$name-b.png'],
          };
        },
      );
      expect(result['passed'], isTrue, reason: jsonEncode(result));
      expect(result['artifacts'].last, {
        'id': 'largeText-b.png',
        'state': 'largeText',
        'viewport': '1180x800',
      });
    },
  );
  test(
    'pattern keys are validated before the audit, advice follows the requested role',
    () async {
      const rules = [
        {
          'check': 'fieldPair',
          'keys': ['from', 'to'],
        },
        {
          'check': 'emptyState',
          'keys': ['title', 'body'],
        },
        {
          'check': 'primaryAction',
          'keys': ['clear'],
        },
        {
          'check': 'summaryRows',
          'keys': ['la', 'va', 'lb', 'vb', 'lc', 'vc'],
        },
        {
          'check': 'sectionStack',
          'keys': ['h1', 'b1', 'h2', 'b2'],
        },
      ];
      Map<String, dynamic> spec(List items) => {
        'designSpec': {'composition': items},
      };
      final screen = _Screen();
      for (final rule in rules) {
        for (final bad in [
          {...rule, 'dp': 10},
          {
            ...rule,
            'keys': rule['check'] == 'primaryAction' ? ['a', 'b'] : ['a'],
          },
        ]) {
          await expectLater(
            visualReview(spec([bad]), screen.call),
            throwsFormatException,
          );
        }
      }
      expect(screen.calls, isEmpty);
      screen.audit = _audit(
        counts: {'compositionErrors': 1},
        facts: {
          'composition': [
            for (final (index, rule) in rules.indexed)
              {
                'viewport': '390x810',
                'rule': index + 1,
                'check': rule['check'],
                'passed': index != 2,
                'actual': '302×40dp',
                'expected': '48dp',
                'source': 'lib/filters.dart:31:5',
              },
          ],
        },
      );
      final review = await visualReview(spec(rules), screen.call);
      expect(screen.calls, ['audit_screen_health']);
      expect(review['audit']['compositionChecked'], rules.length);
      expect(review['passed'], false);
      expect(review['incomplete'], false);
      final finding = review['findings'].single;
      expect(finding['target'], 'clear');
      expect(finding['advice'], contains('VisualDensity.standard'));
      expect(finding['location'], 'lib/filters.dart:31:5');
      expect(
        selectedPatterns(spec(rules)).keys,
        unorderedEquals(designPatterns.keys),
      );
      expect(selectedPatterns({'preview': true}), isEmpty);
    },
  );

  const layoutPlan = <String, dynamic>{
    'viewports': ['phone', '1180x800'],
    'designSpec': {
      'composition': [
        {
          'check': 'start',
          'keys': ['meters', 'km'],
          'at': 'phone',
        },
        {
          'check': 'maxWidth',
          'keys': ['km'],
          'dp': 500,
        },
      ],
    },
  };
  const width = {
    'rule': 2,
    'check': 'maxWidth',
    'actual': '432dp',
    'expected': '≤500dp',
    'passed': true,
  };
  const rows = [
    {
      'viewport': '390x844',
      'rule': 1,
      'check': 'start',
      'actual': '20dp',
      'expected': '0dp',
      'source': 'lib/fields.dart:18:2',
      'passed': false,
    },
    {'viewport': '390x844', ...width},
    {'viewport': '1180x800', ...width},
  ];

  test('a phone-only regression is actionable in one tool call', () async {
    final screen = _Screen()
      ..audit = _audit(
        audited: 2,
        counts: {'compositionErrors': 1, 'weakHierarchy': 1, 'unevenGaps': 2},
        facts: {'composition': rows},
      );
    final review = await visualReview(layoutPlan, screen.call);
    expect(screen.calls, ['audit_screen_health']);
    expect(screen.arguments.single['designSpec'], layoutPlan['designSpec']);
    expect(review['passed'], isFalse);
    expect(review['incomplete'], isFalse);
    expect(review['audit']['compositionChecked'], 3);
    final issues = review['findings'] as List;
    expect(issues.map((i) => i['severity']), ['error', 'advisory', 'advisory']);
    expect(issues.first['location'], 'lib/fields.dart:18:2');
    expect(issues.first['target'], 'km');
    expect(issues.first['viewport'], '390x844');
    expect(issues.first['actual'], '20dp');
    expect(issues.first['expected'], '0dp');
    screen.audit = _audit(
      audited: 2,
      counts: {'compositionErrors': 0, 'weakHierarchy': 1, 'unevenGaps': 2},
      facts: {
        'composition': [
          {...rows.first, 'actual': '0dp', 'passed': true},
          ...rows.skip(1),
        ],
      },
    );
    expect((await visualReview(layoutPlan, screen.call))['passed'], isTrue);
  });

  test(
    'rejects missing, duplicate, wrong-width and inconsistent evidence',
    () async {
      for (final samples in [
        null,
        [rows.first, rows[1], rows[1]],
        [
          {...rows.first, 'viewport': '1180x800'},
          ...rows.skip(1),
        ],
        [
          {...rows.first, 'reason': 'missing'},
          ...rows.skip(1),
        ],
        rows, // the structured count says zero
      ]) {
        final screen = _Screen()
          ..audit = _audit(
            audited: 2,
            counts: {'compositionErrors': 0},
            facts: {'composition': samples},
          );
        final review = await visualReview(layoutPlan, screen.call);
        expect(review['incomplete'], isTrue);
        expect(review['passed'], isFalse);
      }
    },
  );

  test(
    'checks composition rules before an audit can resize anything',
    () async {
      final screen = _Screen();
      for (final rule in [
        {
          'check': 'start',
          'keys': ['a', 'a'],
        },
        {
          'check': 'gapY',
          'keys': ['a', 'b'],
        },
        {
          'check': 'gapX',
          'keys': ['a', 'b'],
          'dp': -1,
        },
        {
          'check': 'start',
          'keys': ['a', 'b'],
          'at': 'desktop',
        },
        {
          'check': 'maxWidth',
          'keys': ['a'],
          'dp': 0,
        },
        {
          'check': 'hierarchy',
          'keys': ['a', 'b'],
          'dp': 2,
        },
        {
          'check': 'top',
          'keys': ['a', 'b'],
          'extra': 0,
        },
      ]) {
        await expectLater(
          visualReview({
            'viewports': ['phone'],
            'designSpec': {
              'composition': [rule],
            },
          }, screen.call),
          throwsFormatException,
        );
      }
      expect(screen.calls, isEmpty);
    },
  );

  test('finds nearby approved values without mutating the input scale', () async {
    final screen = _Screen()
      ..audit = {
        ..._audit(
          counts: {'designMismatches': 6, 'tapTargets': 1, 'lowContrast': 1},
        ),
        'text':
            'Small tap targets (1):\n- Button at lib/bar.dart:4:2: Tap target 24x32 is smaller than 48x48.\n'
            'Low contrast text (1):\n- "private value" contrast 2.10:1 (#FFFFFF on #DADADA), needs 4.5:1 for body text.\n'
            'Outside designSpec (6):\n- Padding lib/toolbar.dart:17:3 padding 13 (×2)\n',
      };
    const spacing = [4, 8, 12, 16, 24];
    final answer = await visualReview({
      'designSpec': {'spacing': spacing},
    }, screen.call);
    final issues = answer['findings'] as List;
    expect(issues[0]['actual'], '24x32');
    expect(issues[0]['minimum'], '48x48');
    expect(issues[1]['actual'], '2.10:1');
    expect(issues[1]['minimum'], '4.5:1');
    expect(issues[2]['property'], 'padding');
    expect(issues[2]['actual'], 13);
    expect(issues[2]['approved'], [12, 16, 8, 4]);
    expect(issues[2]['approvedCount'], 5);
    expect(jsonEncode(answer), isNot(contains('private value')));
  });

  test('strict validation runs before any calls including resize', () async {
    final screen = _Screen();
    for (final spec in <_Json>[
      {'preview': 'yes'},
      {
        'routes': ['/'],
      },
      {'viewports': []},
      {
        'viewports': ['390x844', 'phone'],
      },
      {
        'viewports': ['0x720'],
      },
      {
        'viewports': ['8192x8192'],
      },
      {
        'viewports': ['phone', 'tablet', 'desktop', '300x400', '400x300'],
      },
      {'designSpec': {}},
      {
        'designSpec': {
          'colors': ['red'],
        },
      },
      {
        'designSpec': {
          'spacing': [-1],
        },
      },
      {
        'designSpec': {
          'radii': [double.infinity],
        },
      },
      {
        'designSpec': {'fontSizes': List.filled(129, 18)},
      },
      {
        'designSpec': {
          'fontSize': [18],
        },
      },
      {'pairs': []},
      {'pairs': List.filled(5, _pair())},
      {
        'pairs': [
          _pair(),
          {'reference': 'name'},
        ],
      },
      {
        'pairs': [_pair(target: 'existing')],
      },
      {
        'pairs': [_pair(target: ' ')],
      },
      {
        'pairs': [
          _pair(checks: ['unsupported']),
        ],
      },
      {
        'pairs': [
          _pair(checks: ['fill', 'fill']),
        ],
      },
      {
        'pairs': [_pair(checks: [])],
      },
    ]) {
      await expectLater(visualReview(spec, screen.call), throwsFormatException);
    }
    expect(screen.calls, isEmpty);
  });

  test(
    'one responsive audit collects named preview artifacts and keeps suggestions advisory',
    () async {
      final screen = _Screen()
        ..audit = {
          ..._audit(
            audited: 2,
            counts: {'offGridSpacing': 1, 'outsideScheme': 1},
          ),
          'text':
              '• phone (390x844): findings\n    Spacing off the 4dp grid (review) (1):\n    - Padding lib/tile.dart:26:3 7dp\nOutside the ColorScheme (review) (1):\n  #557788 in Text at lib/label.dart:2:8',
          'artifacts': [
            'a.png',
            {'id': 'b.png', 'bytes': 5500, 'path': 'reports/b.png'},
            {'id': 'c.json', 'bytes': 10000},
          ],
        };
      final spec = {
        'preview': true,
        'viewports': ['phone', '768x1024'],
        'designSpec': {
          'spacing': [4, 8, 16],
          'colors': ['#445566', '#FF001122'],
        },
      };
      final answer = await visualReview(spec, screen.call);
      expect(screen.calls, ['audit_screen_health']);
      expect(screen.arguments.single, {'designQuality': true, ...spec});
      expect(answer['passed'], isTrue);
      expect(answer['incomplete'], isFalse);
      expect(answer['audit']['previews'], 2);
      expect(answer['artifacts'], screen.audit['artifacts']);
      expect(answer['findings'].first['severity'], 'advisory');
      expect(answer['findings'].first['location'], 'lib/tile.dart:26:3');
      expect(answer['findings'].last['location'], 'lib/label.dart:2:8');
    },
  );

  test(
    'counts determine failure even when report text is misleading or capped',
    () async {
      final screen = _Screen()
        ..audit = {
          ..._audit(
            counts: {'overflows': 45, 'designMismatches': 2, 'tapTargets': 1},
          ),
          'text':
              'PASS\nOutside designSpec (2):\n- Container lib/card.dart:9:11 10dp outside scale\n${'x' * 200000}',
        };
      final answer = await visualReview({}, screen.call);
      expect(answer['passed'], isFalse);
      expect(answer['incomplete'], isFalse);
      expect(answer['findings'], hasLength(3));
      expect(answer['findings'].first['count'], 45);
      expect(answer['findings'].last['example'], contains('10dp'));
      expect(answer['findings'].last['location'], 'lib/card.dart:9:11');
      expect(jsonEncode(answer).length, lessThan(1800));
    },
  );

  test(
    'missing, partial, malformed and simulated audits fail closed',
    () async {
      final screen = _Screen();
      for (final reply in <_Json>[
        {'ok': true, 'text': '✓ Clean.'},
        {..._audit(), 'ok': false},
        {..._audit(), 'truncated': true},
        _audit(
          facts: {'status': 'partial', 'reason': 'MediaQuery simulation only.'},
        ),
        _audit(facts: {'restored': false}),
        _audit(facts: {'loading': true}),
        _audit(facts: {'incomplete': true}),
        _audit(facts: {'failed': 1}),
        _audit(facts: {'skipped': 1}),
        _audit(facts: {'findings': {}}),
        _audit(counts: {'overflows': -1}),
        _audit(counts: {'tapTargets': 'unknown'}),
      ]) {
        screen.audit = reply;
        final result = await visualReview({}, screen.call);
        expect(result['passed'], isFalse, reason: '$reply');
        expect(result['incomplete'], isTrue);
      }
      screen.audit = _audit();
      expect(
        (await visualReview({
          'viewports': ['phone', 'desktop'],
        }, screen.call))['incomplete'],
        isTrue,
      );
      for (final files in [
        [],
        ['non-image.json'],
        [
          {'id': 'empty.png', 'bytes': 0},
        ],
      ]) {
        screen.audit = {..._audit(), 'artifacts': files};
        expect(
          (await visualReview({'preview': true}, screen.call))['incomplete'],
          isTrue,
        );
      }
    },
  );

  test(
    'pairs share a visible reference and ignore text content and position',
    () async {
      final screen = _Screen();
      final draft = _inspection('draft');
      draft['widget']['bounds']['y'] = 144;
      draft['style']['padding'][0]['box'] = '90x44';
      screen.overrides['draft'] = {'ok': true, 'result': draft};
      final spec = {
        'pairs': [
          _pair(),
          _pair(target: 'other', checks: ['fill', 'radius', 'size']),
        ],
      };
      final result = await visualReview(spec, screen.call);
      expect(result['passed'], isTrue, reason: '$result');
      expect(screen.calls, [
        'audit_screen_health',
        'assert_widget',
        'inspect_widget',
        'inspect_widget',
        'inspect_widget',
      ]);
      expect(screen.arguments[1]['asserts'], [
        for (final key in ['existing', 'draft', 'other'])
          {'key': key, 'visibility': 'visible'},
      ]);
      expect(screen.arguments[2], {
        'key': 'existing',
        'layout': true,
        'style': true,
      });
      expect(result['comparisons'].first['matched'], ['typography', 'padding']);
      expect(result['comparisons'].last['matched'], ['fill', 'radius', 'size']);
      expect(jsonEncode(result), isNot(contains('private value')));
    },
  );

  test(
    'pinpoints exact target values, fractional size and repair locations, then reads fresh after repair',
    () async {
      final screen = _Screen();
      final draft = _inspection('draft');
      draft['style']['text'][0]['weight'] = 700;
      draft['style']['padding'][0]['ltrb'] = [12, 8, 12, 8];
      draft['style']['boxes'][0] = {'color': '#112233', 'radius': 8};
      draft['layout'] = ['SizedBox  120.4×56  w=120.4 · h=56'];
      screen.overrides['draft'] = {'ok': true, 'text': jsonEncode(draft)};
      final spec = {
        'pairs': [
          _pair(checks: ['typography', 'padding', 'fill', 'radius', 'size']),
        ],
      };
      final result = await visualReview(spec, screen.call);
      expect(result['passed'], isFalse);
      expect(result['incomplete'], isFalse);
      final issues = (result['findings'] as List).cast<Map>();
      expect(issues, hasLength(5));
      for (final issue in issues) {
        expect(issue['target'], 'draft');
        expect(issue['location'], 'lib/draft.dart:42:9');
        expect(issue['referenceLocation'], 'lib/existing.dart:42:9');
        expect(issue['advice'], isNotEmpty);
      }
      expect(issues.first['property'], 'text[0].weight');
      expect(issues.map((i) => i['expected']), [
        500,
        [16, 8, 16, 8],
        '#FF00FF',
        12,
        120.2,
      ]);
      expect(issues.map((i) => i['actual']), [
        700,
        [12, 8, 12, 8],
        '#112233',
        8,
        120.4,
      ]);
      screen.overrides.clear();
      expect((await visualReview(spec, screen.call))['passed'], isTrue);
    },
  );

  test(
    'no inspection after an unrestored audit or failed visibility check',
    () async {
      final spec = {
        'pairs': [_pair()],
      };
      final screen = _Screen()..visible = false;
      expect((await visualReview(spec, screen.call))['incomplete'], isTrue);
      expect(screen.calls, ['audit_screen_health', 'assert_widget']);
      screen.audit = _audit(facts: {'restored': false});
      screen.calls.clear();
      expect((await visualReview(spec, screen.call))['incomplete'], isTrue);
      expect(screen.calls, ['audit_screen_health']);
    },
  );

  test(
    'missing keys, fallback matches, capped or mixed styles cannot pass as identical',
    () async {
      final screen = _Screen();
      final spec = {
        'pairs': [_pair()],
      };
      final mixed = _inspection('draft');
      mixed['style']['text'][0]['mixed'] = true;
      final capped = _inspection('draft');
      capped['style']['padding'] = [...capped['style']['padding'], '+2 more'];
      for (final reply in <_Json>[
        {'ok': false, 'text': 'Missing'},
        {'ok': true, 'text': '{…'},
        {'ok': true, 'text': jsonEncode(_inspection('other'))},
        {
          'ok': true,
          'result': {..._inspection('draft'), 'style': {}},
        },
        {
          'ok': true,
          'result': {..._inspection('draft'), 'truncated': true},
        },
        {'ok': true, 'result': mixed},
        {'ok': true, 'result': capped},
      ]) {
        screen.overrides['draft'] = reply;
        final result = await visualReview(spec, screen.call);
        expect(result['incomplete'], isTrue);
        expect(result['passed'], isFalse);
      }
    },
  );

  test(
    'four independent pairs need at most ten calls and bounded output',
    () async {
      final screen = _Screen();
      final spec = {
        'pairs': [
          for (var i = 0; i < 4; i++)
            {
              'reference': 'known$i',
              'target': 'draft$i',
              'checks': ['typography', 'padding', 'fill', 'radius', 'size'],
            },
        ],
      };
      final result = await visualReview(spec, screen.call);
      expect(result['passed'], isTrue);
      expect(result['comparisons'], hasLength(4));
      expect(screen.calls, hasLength(10));
      expect(jsonEncode(result).length, lessThan(1600));
    },
  );

  test(
    'custom painters and gradient colors cannot establish matching fills',
    () async {
      final screen = _Screen();
      final spec = {
        'pairs': [
          _pair(checks: ['fill']),
        ],
      };
      final data = _inspection('draft');
      for (final extra in [
        {'note': '1 CustomPaint inside: colors not listed.'},
        {
          'boxes': [
            {
              'gradient': ['#112233', '#445566'],
            },
          ],
        },
      ]) {
        screen.overrides['draft'] = {
          'ok': true,
          'result': {
            ...data,
            'style': {...data['style'] as Map, ...extra},
          },
        };
        final result = await visualReview(spec, screen.call);
        expect(result['incomplete'], isTrue);
        expect(result['passed'], isFalse);
      }
    },
  );

  test(
    'session cancellation propagates so the caller can stop its loop',
    () async {
      await expectLater(
        visualReview({}, (_, _) async => throw StateError('cancelled')),
        throwsStateError,
      );
    },
  );
}
