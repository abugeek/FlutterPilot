import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/design_review.dart';
import 'package:fp_server/src/structured_results.dart';
import 'package:mcp_dart/mcp_dart.dart' show TextContent;
import 'package:test/test.dart';

void main() {
  test(
    'a rendered overflow carries its concrete location and review context',
    () {
      final entries =
          errorsVerdict(
                since: [
                  {
                    'exception':
                        'A RenderFlex overflowed by 331 pixels on the bottom.',
                    'widget': 'Column (lib/editor.dart:162:16)',
                    'duringReview': 'largeText',
                    'viewport': '390x810',
                  },
                  {
                    'exception': 'Bad state',
                    'widget': 'private value',
                    'duringReview': 'other',
                    'viewport': 'sensitive',
                  },
                ],
                before: const [],
              )['errors']
              as List;
      expect(entries.first['location'], 'lib/editor.dart:162:16');
      expect(entries.first['duringReview'], 'largeText');
      expect(entries.first['viewport'], '390x810');
      expect(entries.last.containsKey('location'), isFalse);
      expect(entries.last.containsKey('duringReview'), isFalse);
      expect(entries.last.containsKey('viewport'), isFalse);
    },
  );

  for (final (check, min) in [('summaryRows', 6), ('sectionStack', 4)]) {
    test('$check needs distinct pairs and valid failure indices', () {
      Map<String, dynamic> parse(List keys) => parseDesignSpec({
        'composition': [
          {'check': check, 'keys': keys},
        ],
      });
      final keys = List.generate(14, (i) => 'k$i');
      for (final n in [0, 1, 2, 3, if (min == 6) 4, 5, 7, 13, 14]) {
        expect(() => parse(keys.take(n).toList()), throwsFormatException);
      }
      expect(
        () => parse(['a', 'b', 'c', 'd', 'e', 'a']),
        throwsFormatException,
      );
      for (final n in [if (min == 4) 4, 6, 8, 10, 12]) {
        final spec = parse(keys.take(n).toList());
        for (final index in [null, 0, 1, -1, n]) {
          final problem = designCoverageIssue({
            'design': {
              'widgets': n,
              'specChecked': ['composition'],
            },
            'composition': [
              {
                'rule': 1,
                'check': check,
                'passed': false,
                'actual': 'color differs',
                'expected': 'same role',
                'targetIndex': index,
                'referenceIndex': 0,
              },
            ],
          }, spec);
          expect(problem == null, index == 1);
        }
      }
    });
  }
  test(
    'style site IDs need complete anchored data and reveal no labels or paths',
    () {
      const color = {
        'widget': 'Container',
        'location': 'lib/secret.dart:10:3',
        'color': '#FF133456',
      };
      Map? sites(
        List rows, {
        int count = 1,
        bool anchored = true,
        int inset = 0,
      }) => reviewMeasurement({
        'condition': {
          'name': 'current',
          'verified': true,
          'restored': true,
          'scale': 1,
          'inset': inset,
          'deviceInset': inset,
        },
        'anchorVisible': anchored,
        'window': '390x810',
        'unthemedColorCount': count,
        'unthemedColors': rows,
        'spacingGridIssueCount': 0,
        'spacingGridIssues': [],
      }, 'current')?['styleSites'];
      final proof = sites([color])!;
      expect(proof['outsideScheme'].single, hasLength(16));
      expect(proof['offGridSpacing'], isEmpty);
      expect(proof.toString(), isNot(contains('secret')));
      expect(
        sites([
          {...color, 'label': 'private'},
        ]),
        proof,
      );
      expect(sites([color], anchored: false), isNull);
      expect(sites([color], inset: 100), isNull);
      for (final row in [
        {...color, 'color': '#FF133457'},
        {...color, 'widget': 'Text'},
        {...color, 'location': 'lib/secret.dart:11:3'},
      ]) {
        expect(sites([row]), isNot(proof));
      }
      expect(sites([color], count: 2)!['outsideScheme'], isNull);
      expect(
        sites([
          {...color, 'location': '/home/private.dart:1:2'},
        ])!['outsideScheme'],
        isNull,
      );
      expect(
        sites(List.filled(16, color), count: 16)!['outsideScheme'],
        isNull,
      );
    },
  );

  test(
    'a clean audit alone cannot prove the requested layout was measured and restored',
    () {
      const proof = {
        'name': 'keyboardOpen',
        'verified': true,
        'restored': true,
        'scale': 1,
        'inset': 210,
        'deviceInset': 210,
        'other': 'discard',
      };
      Map? sample(Map? stamp, {String condition = 'keyboardOpen'}) =>
          reviewMeasurement({
            'window': '360x752 (dpr: 2)',
            'condition': stamp,
          }, condition);
      for (final visible in [true, false, 'true', null]) {
        final row = reviewMeasurement({
          'window': '360x752',
          'condition': proof,
          'anchorVisible': visible,
          'anchor': 'private',
          'grid': {'visible': 4, 'total': 20, 'label': 'private'},
        }, 'keyboardOpen')!;
        expect(
          row['grid'],
          visible == true ? {'visible': 4, 'total': 20} : null,
        );
        expect(row['anchorVisible'], visible is bool ? visible : null);
        expect(row, isNot(contains('anchor')));
      }
      for (final invalid in [
        {'visible': -1, 'total': 5},
        {'visible': 7, 'total': 5},
        {'visible': 129, 'total': 140},
        {'visible': '2', 'total': 10},
      ]) {
        expect(
          reviewMeasurement({
            'window': '360x752',
            'condition': proof,
            'anchorVisible': true,
            'grid': invalid,
          }, 'keyboardOpen'),
          isNot(contains('grid')),
        );
      }
      expect(sample(proof), {
        'name': 'keyboardOpen',
        'scale': 1,
        'viewport': '360x752',
        'inset': 210,
        'deviceInset': 210,
      });
      for (final invalid in [
        null,
        {...proof, 'restored': false},
        {...proof, 'verified': false},
        {...proof, 'inset': 0},
        {...proof, 'deviceInset': 0},
        {...proof, 'scale': double.nan},
        {...proof, 'name': 'simulatedKeyboard'},
      ]) {
        expect(sample(invalid), isNull);
      }
      expect(
        sample({...proof, 'name': 'largeText'}, condition: 'largeText'),
        isNull,
      );
      expect(
        sample({
          ...proof,
          'name': 'simulatedKeyboard',
        }, condition: 'simulatedKeyboard'),
        isNull,
      );
      expect(
        sample({
          ...proof,
          'name': 'simulatedKeyboard',
          'deviceInset': 0,
        }, condition: 'simulatedKeyboard'),
        isNotNull,
      );
    },
  );
  test('curated checks accept only the expected roles and no dp override', () {
    for (final check in ['fieldPair', 'emptyState', 'primaryAction']) {
      final one = check == 'primaryAction';
      final keys = one ? ['action'] : ['first', 'second'];
      final rule = {'check': check, 'keys': keys};
      final spec = parseDesignSpec({
        'composition': [rule],
      });
      expect(spec['composition'], [rule]);
      for (final bad in [
        {
          ...rule,
          'keys': one ? ['a', 'b'] : ['a'],
        },
        {...rule, 'dp': 16},
      ]) {
        expect(
          () => parseDesignSpec({
            'composition': [bad],
          }),
          throwsFormatException,
        );
      }
      expect(
        designCoverageIssue({
          'design': {
            'widgets': 4,
            'specChecked': ['composition'],
          },
          'composition': [
            {'rule': 1, 'check': check, 'reason': 'Unmeasured'},
          ],
        }, spec),
        contains('Unmeasured'),
      );
    }
  });

  test('captures only bounded component measurements and app locations', () {
    const row = {
      'role': 'List/Item/Padding (dark ltr 16.00)',
      'property': 'padding',
      'value': '[15,8,15,8]',
      'count': 7,
      'source': 'lib/foo.dart:19:1',
      'key': 'secret',
      'text': 'private',
    };
    Map sample(List rows) => {
      'window': '390x810 @1.0x',
      'conventions': {'truncated': false, 'rows': rows},
    };
    final result = conventionSample(sample([row]))!;
    expect(result['viewport'], '390x810');
    expect(conventionSummary(result), contains('padding [15,8,15,8] ×7'));
    expect(
      conventionSummary(
        conventionSample(
          sample([
            row,
            {...row, 'value': '[8,8,8,8]'},
          ]),
        )!,
      ),
      contains('No consistent group'),
    );
    expect(
      conventionSummary({...result, 'truncated': true}),
      contains('Incomplete'),
    );
    expect(result['rows'].single, {
      'role': row['role'],
      'property': 'padding',
      'value': '[15,8,15,8]',
      'count': 7,
      'source': 'lib/foo.dart:19:1',
    });
    expect(
      conventionSample(
        sample([
          {...row, 'source': '/tmp/private.dart:9:1'},
        ]),
      )!['rows'].single,
      isNot(contains('source')),
    );
    expect(conventionSample(sample(List.filled(49, row))), isNull);
    for (final invalid in [
      {'count': 0},
      {'role': 'a\nb'},
      {'property': 'text'},
      {'value': 'secret'},
    ]) {
      expect(
        conventionSample(
          sample([
            {...row, ...invalid},
          ]),
        ),
        isNull,
      );
    }
    final verdict = auditVerdict(
      requested: 0,
      visited: 0,
      audited: 1,
      failed: 0,
      skipped: 0,
      findings: {'peerDrift': 1},
      restored: true,
      incomplete: false,
      loading: false,
      conventions: [result],
    );
    expect(structuredProblems('audit_screen_health', verdict), isEmpty);
    expect(verdict['findings']['peerDrift'], 1);
  });

  test('scope applies to both evidence and missing-key checks', () {
    final spec = parseDesignSpec({
      'composition': [
        {
          'check': 'top',
          'keys': ['a', 'b'],
          'at': 'desktop',
        },
        {
          'check': 'maxWidth',
          'keys': ['c'],
          'dp': 300,
        },
      ],
    });
    final data = {
      'design': {
        'widgets': 3,
        'specChecked': ['composition'],
      },
      'composition': [
        {'rule': 1, 'check': 'top', 'reason': 'no visible match'},
        {
          'rule': 2,
          'check': 'maxWidth',
          'actual': '296dp',
          'expected': '≤300dp',
          'passed': true,
        },
      ],
    };
    expect(designCoverageIssue(data, spec, viewport: 'phone'), isNull);
    expect(compositionRows(data, spec, 'phone').single['rule'], 2);
    expect(
      designCoverageIssue(data, spec, viewport: 'desktop'),
      contains('no visible match'),
    );
    expect(compositionRows(data, spec, 'desktop'), hasLength(2));
    expect(
      designCoverageIssue({'design': data['design']}, spec),
      contains('Update fp_sdk'),
    );
  });

  test('normalizes RGB, ARGB, fractional sizes and duplicate tokens', () {
    expect(
      parseDesignSpec({
        'spacing': [0, 6, 6.0, 12],
        'colors': ['#abcdef', '#FFABCDEF', '#902825ad'],
        'fontSizes': [14, 15.5],
        'radii': [7],
      }),
      {
        'spacing': [0, 6, 12],
        'colors': ['#FFABCDEF', '#902825AD'],
        'fontSizes': [14, 15.5],
        'radii': [7],
      },
    );
  });

  test('invalid designSpec never means no violations', () {
    for (final spec in [
      {},
      {
        'fontSize': [14],
      },
      {
        'colors': ['purple'],
      },
      {
        'colors': ['#abxdef'],
      },
      {
        'spacing': [-1],
      },
      {
        'spacing': [double.nan],
      },
      {'composition': []},
      {
        'composition': [
          {
            'check': 'start',
            'keys': ['a', 'a'],
          },
        ],
      },
      {
        'composition': [
          {
            'check': 'gapX',
            'keys': ['a', 'b'],
          },
        ],
      },
      {
        'composition': [
          {
            'check': 'gapY',
            'keys': ['a', 'b'],
            'dp': -1,
          },
        ],
      },
      {
        'composition': [
          {
            'check': 'hierarchy',
            'keys': ['a', 'b'],
            'dp': 0,
          },
        ],
      },
      {
        'composition': [
          {
            'check': 'maxWidth',
            'keys': ['a'],
            'dp': 0,
          },
        ],
      },
      {'radii': []},
      {'radii': 'all'},
      {'spacing': List.filled(129, 1)},
    ]) {
      expect(() => parseDesignSpec(spec), throwsFormatException);
    }
  });

  test('checks for absent measurements and older SDKs', () {
    const spec = {
      'colors': ['#FF123456'],
    };
    expect(designCoverageIssue({}, spec), contains('Update fp_sdk'));
    expect(
      designCoverageIssue({'unavailable': 'no tracking'}, spec),
      'no tracking',
    );
    final design = <String, dynamic>{
      'widgets': 2,
      'specChecked': ['colors'],
      'values': {},
    };
    expect(designCoverageIssue({'design': design}, spec), contains('colors'));
    design['values'] = {
      'colors': {'#FF123456': 1},
    };
    expect(designCoverageIssue({'design': design}, spec), isNull);
  });

  test('inventory distinguishes debug samples, no samples and hidden apps', () {
    final data = <String, dynamic>{
      'design': {
        'values': {
          'spacing': {'6': 4, '8': 1},
        },
        'distinct': {'spacing': 3},
      },
      'frames': {'sampleCount': 0},
    };
    expect(designInventory(data), contains('6×4, 8 (+1 more)'));
    expect(designInventory(data), contains('No samples'));
    data['frames'] = {'sampleCount': 20, 'note': 'hidden'};
    expect(designInventory(data), contains('Frames unavailable. hidden'));
    data['frames'] = {
      'sampleCount': 20,
      'frameBudgetMs': 8.33,
      'jankCount': 2,
      'p90FrameMs': 9,
      'avgBuildDurationMs': 3,
      'avgRasterDurationMs': 2,
    };
    expect(designInventory(data), contains('debug estimate, rolling'));
    data['build'] = 'profile';
    expect(
      designInventory(data),
      contains('profile, rolling)  2/20 over 8.33ms'),
    );
  });

  test('structured verdict preserves design and layout counts', () {
    const counts = {
      'offGridSpacing': 1,
      'offGridRadii': 2,
      'outsideScheme': 3,
      'clippedElements': 4,
      'clippedText': 5,
      'crampedScrollables': 6,
      'coveredText': 7,
      'designMismatches': 8,
      'compositionErrors': 9,
      'weakHierarchy': 10,
      'unevenGaps': 11,
      'textHeight': 12,
      'smallNavigation': 13,
      'narrowText': 14,
      'fieldAlignment': 15,
      'cardStack': 16,
      'rowAlignment': 17,
      'gridSpace': 18,
      'gridAlignment': 19,
      'panelGutters': 20,
      'panelAlignment': 21,
      'nestedPanels': 22,
    };
    final hints = <Map<String, dynamic>>[];
    for (final view in ['390x810', '1180x800']) {
      addLayoutHint(hints, 'textHeight', '$view @2.0x', [
        {'source': '/private/lib/example.dart:1:2', 'details': 'bad'},
        {
          'source': 'lib/tile.dart:22:10',
          'details': '82dp in 48dp',
          'count': 5,
          'text': 'private copy',
        },
      ]);
    }
    expect(hints.single, {
      'kind': 'textHeight',
      'source': 'lib/tile.dart:22:10',
      'viewport': '390x810',
      'count': 5,
      'details': '82dp in 48dp',
    });
    final result = auditVerdict(
      requested: 0,
      visited: 0,
      audited: 1,
      failed: 0,
      skipped: 0,
      layoutHints: hints,
      conditions: [
        {
          'name': 'current',
          'viewport': '390x810',
          'anchorVisible': true,
          'scale': 1,
          'inset': 0,
          'deviceInset': 0,
          'grid': {'visible': 6, 'total': 20},
        },
      ],
      findings: counts,
      composition: [
        {
          'rule': 1,
          'check': 'gapY',
          'viewport': '390x810',
          'passed': false,
          'actual': '4dp',
          'expected': '8dp',
        },
      ],
      restored: true,
      incomplete: false,
      loading: false,
    );
    expect(structuredProblems('audit_screen_health', result), isEmpty);
    expect(result['layoutHints'], hints);
    expect(
      structuredProblems('execute_action_chain', {
        'passed': true,
        'completedSteps': 1,
        'totalSteps': 1,
        'review': {'incomplete': false, 'findings': result['findings']},
      }),
      isEmpty,
    );
    for (final entry in counts.entries) {
      expect(result['findings'][entry.key], entry.value);
    }
  });

  final server = FlutterPilotServer(vmServiceUri: 'ws://localhost:8888');
  test('rejects unreviewable combinations before changing the app', () async {
    for (final args in <Map<String, dynamic>>[
      {'preview': true, 'viewports': List.filled(5, 'tablet')},
      {
        'preview': true,
        'routes': ['/'],
      },
      {'designQuality': true, 'keyboardInset': 280},
      {
        'viewports': ['phone'],
        'designSpec': {
          'composition': [
            {
              'check': 'top',
              'keys': ['a', 'b'],
              'at': 'desktop',
            },
          ],
        },
      },
      {
        'designSpec': {
          'spacing': [-1],
        },
        'routes': ['/'],
      },
      {
        'category': 'tokens',
        'viewports': ['phone'],
      },
    ]) {
      final result = await server.callToolForTest('audit_screen_health', args);
      expect(result.isError, isTrue);
      expect(result.structuredContent?['audited'], 0);
      expect(result.structuredContent?['incomplete'], isTrue);
      expect(
        (result.content.first as TextContent).text,
        isNot(contains('Not connected')),
      );
    }
  });

  test('step screenshots are refused before the first tap', () async {
    final result = await server.callToolForTest('execute_action_chain', {
      'screenshot': true,
      'steps': [
        {
          'tool': 'tap_widget',
          'arguments': {'key': 'Save'},
        },
        {
          'tool': 'tap_widget',
          'arguments': {'key': 'Back', 'screenshot': true},
        },
      ],
    });
    expect(result.isError, isTrue);
    expect(result.structuredContent?['completedSteps'], 0);
    expect(result.content, hasLength(1));
    expect((result.content.single as TextContent).text, contains('top-level'));
  });

  test('a visual wait needs a previous full screen', () async {
    final result = await server.callToolForTest('capture_screenshot', {
      'waitForChangeMs': 0,
    });
    expect(result.isError, isTrue);
    expect((result.content.single as TextContent).text, contains('same scale'));
  });

  test('review does not attempt a screenshot on invalid actions', () async {
    final result = await server.callToolForTest('execute_action_chain', {
      'steps': [
        {'tool': 'does_not_exist'},
      ],
      'review': true,
    });
    expect(result.isError, isTrue);
    expect(result.structuredContent?['completedSteps'], 0);
    expect(result.content, hasLength(1));
  });
}
