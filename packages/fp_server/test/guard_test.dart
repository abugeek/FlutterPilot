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
}
