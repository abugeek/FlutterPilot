import 'dart:convert';
import 'dart:io';

import 'package:fp_server/src/action_chain.dart';
import 'package:fp_server/src/action_matrix.dart';
import 'package:fp_server/src/control_cursor.dart';
import 'package:fp_server/src/design_reference.dart';
import 'package:fp_server/src/failure_guard.dart';
import 'package:fp_server/src/sdk_protocol.dart';
import 'package:fp_server/src/session_trace.dart';
import 'package:fp_server/src/structured_results.dart';
import 'package:test/test.dart';

void main() {
  test('row plans and breakpoint results satisfy the closed MCP contracts', () {
    final plan = {
      ...actionChainVerdict(passed: true, completedSteps: 4, totalSteps: 4),
      'totalRows': 2,
      'completedRows': 2,
      'report': 'steps.json',
    };
    expect(
      structuredContracts['execute_action_chain']!.problems(plan),
      isEmpty,
    );
    final sweep = {
      ...auditVerdict(
        requested: 0,
        visited: 0,
        audited: 1,
        failed: 0,
        skipped: 0,
        findings: const {},
        restored: true,
        incomplete: false,
        loading: false,
      ),
      'breakpoints': {
        'inset': 304,
        'samples': [
          {
            'requested': '1004x681',
            'actual': '1004x681',
            'exact': true,
            'bounds': [
              {
                'key': 'field',
                'x': 319.0,
                'y': 180.0,
                'width': 320.0,
                'height': 48.0,
              },
            ],
          },
        ],
      },
    };
    expect(
      structuredContracts['audit_screen_health']!.problems(sweep),
      isEmpty,
    );
  });

  test(
    'control revisions reject stale, moved, duplicate or changed controls',
    () {
      final cursor = ControlCursor();
      const row = {
        'key': 'note',
        'text': 'Draft',
        'bounds': {'x': 4},
      };
      final first = cursor.read([row], '/', 'start');
      final token = first['cursor'];
      expect(cursor.resolve('$token:0')!['guardRow'], jsonEncode(row));
      expect(cursor.read([row], '/', token)['unchanged'], true);
      final moved = cursor.read(
        [
          {
            ...row,
            'bounds': {'x': 9},
          },
        ],
        '/',
        token,
      );
      expect(moved['controls'], hasLength(1));
      expect(cursor.resolve('$token:0'), isNull);
      final next = cursor.read([row, row], '/', moved['cursor']);
      expect(next['refIndices'], isEmpty);
      expect(cursor.resolve('${next['cursor']}:0'), isNull);
      final reduced = cursor.read([row], '/', next['cursor']);
      expect(reduced['count'], 1);
      expect(reduced['controls'], isEmpty);
      final route = cursor.read([row], '/two', reduced['cursor']);
      expect(route['full'], true);
      expect(
        cursor.read([row], '/two', route['cursor'], compact: true)['full'],
        true,
      );
      expect(
        cursor.read(List.filled(251, row), '/', 'start')['overflow'],
        true,
      );
    },
  );

  test(
    'screen or target changes reopen a failed tap, unknown screen cannot block',
    () {
      final guard = FailureGuard();
      String? signature(String target, String route) => FailureGuard.signature(
        {'key': target},
        {'route': route, 'elements': []},
      );
      final v = signature('x', '/');
      expect(guard.failed(v), false);
      expect(guard.blocked(v), false);
      expect(guard.failed(v), true);
      expect(guard.blocked(v), true);
      expect(guard.blocked(signature('y', '/')), false);
      expect(guard.blocked(signature('x', '/next')), false);
      expect(guard.failed(null), false);
      expect(guard.blocked(v), false);
    },
  );

  test(
    'wait labels survive commas and old SDKs refuse lossy postconditions',
    () {
      final labels = ['Hello, world', 'hi'];
      expect(jsonDecode(waitLabels(labels, 4)['anyOfJson']!), labels);
      expect(
        validateSdkArguments('tap_widget', {'anyOf': labels}, 3),
        isNotNull,
      );
      expect(waitLabels(['a', 'b'], 3), {'anyOf': 'a,b'});
      expect(
        validateSdkArguments('assert_widget', {'key': 'a', 'text': ''}, 3),
        isNotNull,
      );
      expect(
        validateSdkArguments('assert_widget', {'key': 'a', 'text': ''}, 4),
        isNull,
      );
      expect(
        validateSdkArguments('wait_for', {'key': 'a', 'visibility': 'no'}, 4),
        isNotNull,
      );
    },
  );

  const steps = [
    {
      'tool': 'enter_text',
      'arguments': {'key': 'A', 'text': '{{input}}'},
    },
    {
      'tool': 'assert_widget',
      'arguments': {'key': 'B', 'text': '{{result}}'},
    },
  ];
  const sample = {'input': '1500', 'result': '1.5'};
  ChainPreflight preflight(List steps) => preflightChain(
    steps,
    allowedTools: {'enter_text', 'assert_widget'},
    isAvailable: (_) => true,
    profileRefusal: (_) => null,
    gate: (_, args) => (args: args, problem: null),
  );
  test(
    'full row preflight, bounded native calls, checks scoped to one field',
    () {
      final matrix = ActionMatrix.prepare(
        steps,
        List.filled(50, sample),
        preflight,
      );
      expect(matrix.batches.map((b) => b.length), [16, 16, 16, 16, 16, 16, 4]);
      expect(matrix.steps.last, containsPair('target', 'B'));
      expect(matrix.steps.last, containsPair('text', '1.5'));
      expect(matrix.steps.last, containsPair('exact', 'true'));
      for (final rows in [
        [],
        List.filled(101, sample),
        [
          sample,
          {'input': 'x'},
        ],
        [
          sample,
          {...sample, 'unused': 1},
        ],
        [
          {...sample, 'input': 12},
        ],
        [
          {...sample, 'input': 'x' * 300000},
        ],
      ]) {
        expect(
          () => ActionMatrix.prepare(steps, rows, preflight),
          throwsFormatException,
        );
      }
      expect(
        () => ActionMatrix.prepare(
          [steps.first],
          [
            {'input': 'x'},
          ],
          preflight,
        ),
        throwsFormatException,
      );
      expect(
        () => ActionMatrix.prepare(
          [
            {
              'tool': 'tap_widget',
              'arguments': {'key': 'A'},
            },
          ],
          [sample],
          preflight,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'tracing isolates concurrent requests and only accepts numeric stages',
    () async {
      await Future.wait([
        for (final i in [1, 3])
          SessionTrace.run(true, () async {
            SessionTrace.collect({
              'lookup': i,
              'settle': -1,
              'secret': 'value',
              'field': 17,
            });
            SessionTrace.add('queue', Duration(microseconds: i));
            if (i == 1) SessionTrace.noteRepeat();
            await Future<void>.delayed(Duration.zero);
            expect(SessionTrace.current, {'lookup': i, 'queue': i});
            expect(SessionTrace.repeated, i == 1);
          }),
      ]);
      expect(SessionTrace.current, isNull);
    },
  );

  test('a cached reference index follows every edit on disk', () {
    final dir = Directory.systemTemp.createTempSync('fp_design_cache_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final lib = Directory('${dir.path}/lib')..createSync();
    final main = File('${lib.path}/main.dart');
    final tile = File('${lib.path}/tile.dart');
    Object? lookup() => jsonEncode(
      DesignReference.cached(dir.path).describe({
        'source': {'type': 'ActionTile', 'loc': 'lib/main.dart:1:22'},
      }),
    );
    String fresh() => jsonEncode(
      DesignReference(dir.path).describe({
        'source': {'type': 'ActionTile', 'loc': 'lib/main.dart:1:22'},
      }),
    );

    main.writeAsStringSync('Widget example() =>  ActionTile(height: 16);');
    tile.writeAsStringSync('class ActionTile {}');
    final old = DateTime.now().subtract(const Duration(minutes: 1));
    main.setLastModifiedSync(old);
    tile.setLastModifiedSync(old);
    expect(lookup(), fresh());
    expect(lookup(), contains('height'));

    // The same length: only the time tells.
    main.writeAsStringSync('Widget example() =>  ActionTile(margin: 16);');
    expect(lookup(), fresh());
    expect(lookup(), contains('margin'));

    // Again at once, with the time the file system gave the edit before.
    final tick = main.lastModifiedSync();
    main.writeAsStringSync('Widget example() =>  ActionTile(border: 16);');
    main.setLastModifiedSync(tick);
    expect(lookup(), contains('border'));

    tile.deleteSync();
    expect(lookup(), fresh());
  });

  test(
    'references tie actual constructor parameters to a call and nearby styles',
    () {
      final dir = Directory.systemTemp.createTempSync('fp_design_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final lib = Directory('${dir.path}/lib')..createSync();
      File('${lib.path}/main.dart').writeAsStringSync('''
class ActionTile {}
const double drawerBreakpoint = 650;
const double pixelWidth1Column = 700;
Widget example() =>
ActionTile(color: Theme.of(context).colorScheme.primary, variant: Variant.small);
''');
      final index = DesignReference(dir.path);
      final result = index.describe({
        'source': {'type': 'ActionTile', 'loc': 'lib/main.dart:5:1'},
      });
      final call = (result['calls'] as List).single;
      expect(call['declarationCandidate'], 'lib/main.dart:1');
      expect(call['parameters'], ['color', 'variant']);
      expect(result['nearbyCandidates'], contains('theme'));
      expect(
        index.describe({
          'source': {'type': 'ActionTile', 'loc': '../main.dart:5:1'},
        })['calls'],
        isEmpty,
      );
      final inset = DesignReference.innerInset([
        'Viewport  960×681  w=960',
        'Row  1264×681  w=1264',
      ]);
      expect(inset, 304);
      final plan = BreakpointPlan(
        {
          'keys': ['a'],
        },
        source: index,
        observedInset: inset,
      );
      expect(plan.viewports, [
        '649x800',
        '650x800',
        '651x800',
        '1003x800',
        '1004x800',
        '1005x800',
      ]);
      expect(
        BreakpointPlan({
          'widths': [700, 701],
          'inset': 304,
        }).viewports,
        hasLength(4),
      );
      for (final bad in [
        {'widths': []},
        {
          'widths': [123],
        },
        {'height': -2},
        {
          'keys': [1],
        },
        {
          'widths': [500],
          'bogus': true,
        },
      ]) {
        expect(() => BreakpointPlan(bad), throwsFormatException);
      }
    },
  );
}
