import 'dart:convert';
import 'dart:io';

import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/action_chain.dart';
import 'package:fp_server/src/guard_compiler.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('guard-'));
  tearDown(() => root.deleteSync(recursive: true));

  File write(String path, String content) => File('${root.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  test(
    'Dart, setup, fixture and generated changes invalidate different caches',
    () {
      final config = write(
        'app/.dart_tool/package_config.json',
        '{"packages":[{"name":"local","rootUri":"../../shared"}]}',
      );
      GuardInputs read() => GuardInputs(Directory('${root.path}/app'), config);
      final main = write('app/lib/main.dart', 'a');
      final lib = write('shared/lib/build/part.dart', 'b');
      final base = read();
      main.writeAsStringSync('z');
      lib.deleteSync();
      write('app/.dart_tool/flutterpilot/guard.log', 'log');
      write('app/flutterpilot/reports/test/1.png', 'image');
      expect(read().rebuild(base), false);
      expect(
        read().changed(base),
        unorderedEquals([p.normalize(main.path), p.normalize(lib.path)]),
      );
      write('app/flutterpilot/flows/test.json', '[]');
      expect(read().fixturesChanged(base), true);
      expect(read().rebuild(base), false);
      for (final path in [
        'app/pubspec.yaml',
        'app/pubspec.lock',
        'app/art/logo.png',
        'app/android/app/src/main/AndroidManifest.xml',
        'app/ios/Runner/Info.plist',
        'shared/assets/data',
        'app/flutterpilot/launch.json',
      ]) {
        final file = write(path, 'old');
        final snapshot = read();
        file.writeAsStringSync('new');
        expect(read().rebuild(snapshot), true, reason: path);
        file.deleteSync();
        expect(read().rebuild(snapshot), true, reason: path);
      }
    },
  );

  test('a Dart edit in a workspace member needs no full rebuild', () {
    final config = write(
      '.dart_tool/package_config.json',
      '{"packages":[{"name":"all","rootUri":"../"},'
          '{"name":"shop","rootUri":"../apps/shop"}]}',
    );
    write('apps/shop/pubspec.yaml', 'name: shop');
    final main = write('apps/shop/lib/main.dart', 'a');
    // Not a package: its files could be anything's input.
    final other = write('data/lib/gen.dart', 'a');
    GuardInputs read() =>
        GuardInputs(Directory('${root.path}/apps/shop'), config);
    final base = read();
    main.writeAsStringSync('b');
    expect(read().rebuild(base), isFalse);
    expect(read().changed(base), [p.normalize(main.path)]);
    other.writeAsStringSync('b');
    expect(read().rebuild(base), isTrue);
  });

  test('the configured target can be inside a normally skipped folder', () {
    final config = write('.dart_tool/package_config.json', '{"packages":[]}');
    final target = write('test/dev.dart', 'East');
    final helper = write('test/build/part.dart', 'old');
    write(
      'flutterpilot/launch.json',
      '{"command":["flutter","run","-t","test/dev.dart"]}',
    );
    final base = GuardInputs(root, config);
    helper.writeAsStringSync('new');
    expect(GuardInputs(root, config).rebuild(base), isTrue);
    helper.writeAsStringSync('old');
    target.deleteSync();
    expect(GuardInputs(root, config).rebuild(base), isTrue);
  });

  test(
    'failure and source hints only change order, line points at the step',
    () {
      final steps = [
        {
          'tool': 'tap_widget',
          'arguments': {'key': 'Open'},
        },
        {
          'tool': 'assert_widget',
          'arguments': {'text': 'Saved'},
        },
      ];
      final flow = HeadlessFlow.read(
        root,
        write('flow.json', const JsonEncoder.withIndent('  ').convert(steps)),
      );
      expect(flow.priority({'flow.json'}, ''), 0);
      expect(flow.priority({}, "Text('Saved')"), 1);
      expect(flow.priority({}, 'other'), 2);
      expect(flow.priority({}, "Text('Saved items')"), 2);
      expect(flow.location(2), 'flow.json:9');
    },
  );

  test(
    'recording does not accept single characters, refs or silent submits',
    () {
      bool accepts(String tool, Map<String, dynamic> args) =>
          recordableStep((tool: tool, arguments: args));
      expect(accepts('press_key', {'key': 'a'}), false);
      expect(accepts('press_key', {'key': 'enter'}), true);
      expect(accepts('enter_text', {'text': 'example', 'key': 'Search'}), true);
      expect(accepts('enter_text', {'text': 'x', 'submit': true}), false);
      expect(accepts('tap_widget', {'ref': 'e1'}), false);
      expect(accepts('tap_widget', {'key': '#1'}), false);
      expect(accepts('navigate_to', {'route': '/go?token=example'}), false);
      expect(accepts('assert_widget', {'text': 'Bearer synthetic'}), false);
      expect(
        accepts('enter_text', {'key': 'notes', 'text': 'password=example'}),
        false,
      );
    },
  );

  test(
    'snapshot validates content, generated files, toolchain and command',
    () {
      final app = Directory('${root.path}/app');
      final config = write(
        'app/.dart_tool/package_config.json',
        '{"packages":[]}',
      );
      final source = write('app/lib/main.dart', 'aa');
      final asset = write('app/images/a', 'a' * 1048576);
      final external = write('package/lib/file.dart', 'aa');
      final entry = write('app/.dart_tool/flutterpilot/guard_main.dart', 'aa');
      // Another spelling of the paths in the stamp, as / and \ are on Windows.
      final bundle = '${app.path}/./.dart_tool/flutterpilot/bundle';
      final kernel = write(
        'app/.dart_tool/flutterpilot/bundle/kernel_blob.bin',
        'aa',
      );
      final id = 'a' * 32;
      write('app/.dart_tool/flutterpilot/bundle/.last_build_id', id);
      final stamp = write(
        'app/.dart_tool/flutter_build/$id/build.stamp',
        jsonEncode({
          'inputs': [entry.path, source.path, external.path],
          'outputs': [kernel.path],
        }),
      );
      final tools = [
        for (final name in [
          'engine.stamp',
          'flutter_tools.snapshot',
          'dart-sdk/version',
          'dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot',
          'artifacts/engine/common/flutter_patched_sdk/platform_strong.dill',
        ])
          write('bin/cache/$name', 'aa'),
      ];
      const command = ['-dTargetFile=.dart_tool/flutterpilot/guard_main.dart'];
      FlowCache cache({bool seed = false}) =>
          FlowCache(GuardInputs(app, config), incremental: seed);
      bool hit() => cache().reuse(bundle, command, root.path);
      expect(hit(), isFalse);
      cache().save(bundle, command, root.path);
      expect(hit(), isTrue);
      expect(
        cache().reuse(bundle, [...command, '-dDartDefines=QQ=='], root.path),
        false,
      );
      for (final file in [
        source,
        asset,
        external,
        entry,
        kernel,
        stamp,
        ...tools,
      ]) {
        final data = file.readAsStringSync();
        final time = file.lastModifiedSync();
        file.writeAsStringSync('b${data.substring(1)}');
        file.setLastModifiedSync(time);
        expect(hit(), isFalse, reason: file.path);
        final seed = cache(seed: true);
        expect(
          seed.reuse(bundle, command, root.path),
          file == source,
          reason: file.path,
        );
        if (file == source) expect(seed.changes, [p.normalize(file.path)]);
        file.writeAsStringSync(data);
      }
      write('app/flutterpilot/flows/extra.json', '[]');
      expect(hit(), isTrue);
      write('app/lib/added.dart', 'bb');
      expect(cache(seed: true).reuse(bundle, command, root.path), isFalse);
      write('app/.dart_tool/flutterpilot/bundle.json', 'broken');
      expect(hit(), isFalse);
    },
  );

  test(
    'only a twice-confirmed identical initial wait can block another check',
    () async {
      HeadlessFlow make(String name, {int ms = 5000, bool fixed = true}) =>
          HeadlessFlow.parse(
            root,
            File('${root.path}/$name.json'),
            jsonEncode({
              if (fixed) 'clock': '2026-01-01T12:00:00Z',
              'steps': [
                {
                  'tool': 'wait_for',
                  'arguments': {'key': 'Feed', 'timeoutMs': ms},
                },
                {
                  'tool': 'assert_widget',
                  'arguments': {'text': name},
                },
              ],
            }),
          );
      final a = make('a'),
          b = make('b'),
          c = make('c'),
          slow = make('slow', ms: 8000),
          live = make('live', fixed: false);
      final flows = [a, b, c, slow, live];
      final batch = FlowFailures()..schedule(flows);
      expect(flows[2], slow);
      expect(batch.observe(a, 1, 'error.dart:2'), isNull);
      expect(await batch.blocker(c, 0), isNull);
      expect(batch.observe(b, 1, 'error.dart:2'), a.location(1));
      expect(await batch.blocker(c, 3), a.location(1));
      expect(await batch.blocker(slow, 3), isNull);
      expect(await batch.blocker(live, 3), isNull);
      for (final passed in [false, true]) {
        final next = FlowFailures()..schedule(flows);
        next.observe(a, 1, 'error.dart:2');
        if (passed) next.reached(c);
        next.observe(b, 1, passed ? 'error.dart:2' : 'error.dart:3');
        expect(await next.blocker(c, 3), isNull);
      }
      final log = <String>[];
      final first = FlowFailures();
      final messages = ['full error', 'stack trace'];
      expect(first.report(a, 1, 'error.dart:2', messages, log.add), 2);
      expect(log.single, 'FAIL ${a.location(1)} full error | stack trace');
      expect(first.report(b, 1, 'error.dart:2', messages, log.add), 0);
      expect(log, hasLength(1));
      expect(
        messages.single,
        'step 1: same error as ${a.location(1)} (error.dart:2)',
      );
      expect(first.report(c, 1, null, ['unrelated'], log.add), 1);
      expect(log.last, contains('unrelated'));

      final exhaustive = FlowFailures();
      exhaustive.observe(a, 1, 'error.dart:2');
      exhaustive.observe(b, 1, 'error.dart:2');
      expect(await exhaustive.blocker(c, 3), isNull);
    },
  );
}
