import 'dart:convert';
import 'dart:io';

import 'package:fp_server/src/app_launcher.dart';
import 'package:fp_server/src/headless.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory app;

  void packages(List<String> names, {bool sdkHasHeadless = true}) {
    for (final name in names) {
      Directory('${app.path}/pkgs/$name/lib').createSync(recursive: true);
    }
    if (sdkHasHeadless) {
      File('${app.path}/pkgs/fp_sdk/lib/headless.dart').createSync();
    }
    File('${app.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'packages': [
            for (final name in names)
              {'name': name, 'rootUri': '../pkgs/$name', 'packageUri': 'lib/'},
          ],
        }),
      );
  }

  String entrypoint() => File(headlessEntrypointFile(app)).readAsStringSync();

  setUp(() {
    app = Directory.systemTemp.createTempSync('fp_headless_');
    File('${app.path}/pubspec.yaml').writeAsStringSync('name: shop\n');
    File('${app.path}/lib/main.dart').createSync(recursive: true);
  });
  tearDown(() => app.deleteSync(recursive: true));

  test('names', () {
    expect(isHeadless('headless'), isTrue);
    expect(isHeadless('headless-2'), isTrue);
    for (final other in [null, 'macos', 'headless-', 'headless-../x']) {
      expect(isHeadless(other), isFalse, reason: '$other');
    }
  });

  test('runs share one build of the wrapped main, and nothing they store', () {
    packages(['fp_sdk']);
    final command = launchCommandFor(app, device: 'headless-2');
    expect('$command', 'headless-2');
    expect(command.command.reversed.take(3).toList().reversed, [
      headlessFlag,
      app.absolute.path,
      'headless-2',
    ]);
    final source = entrypoint();
    expect(source, contains("import 'package:shop/main.dart' as app;"));
    expect(source, contains('runHeadless(app.main'));
    expect(
      headlessTarget(headlessEntrypointFile(app)),
      'package:shop/main.dart',
    );
    expect(
      headlessEnvironment(app, 'headless')['FLUTTERPILOT_DATA_DIR'],
      isNot(headlessEnvironment(app, 'headless-2')['FLUTTERPILOT_DATA_DIR']),
    );
    expect(source, isNot(contains('sqflite')));
    expect(headlessNote(app), isNull);
  });

  test("launch.json's own command and target are kept", () {
    packages(['fp_sdk']);
    File('${app.path}/flutterpilot/launch.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        r'{"command": ["./run.sh", "${device}", "-t", "tool/pilot.dart"], '
        '"device": "macos"}',
      );
    final command = launchCommandFor(app, device: 'headless');
    expect(command.fromConfig, isTrue);
    expect(command.command.take(2), ['./run.sh', 'flutter-tester']);
    expect(command.command.skip(2), [
      '-t',
      p.join('.dart_tool', 'flutterpilot', 'headless_main.dart'),
    ]);
    expect(entrypoint(), contains("import '../../tool/pilot.dart' as app;"));
  });

  test('refuses what cannot run headless, saying why', () {
    Matcher refuses(String text) => throwsA(
      isA<FormatException>().having(
        (e) => e.message,
        'message',
        contains(text),
      ),
    );
    expect(
      () => launchCommandFor(app, device: 'headless'),
      refuses('flutter pub get'),
    );
    packages(['shop'], sdkHasHeadless: false);
    expect(() => launchCommandFor(app, device: 'headless'), refuses('fp init'));
    packages(['fp_sdk'], sdkHasHeadless: false);
    expect(
      () => launchCommandFor(app, device: 'headless'),
      refuses('fp upgrade'),
    );
    expect(
      () => launchCommandFor(app, device: 'headless', mode: 'profile'),
      refuses('debug'),
    );
    File('${app.path}/flutterpilot/launch.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"command": ["./run_macos.sh"]}');
    expect(
      () => launchCommandFor(app, device: 'headless'),
      refuses(r'${device}'),
    );
  });

  test('sqflite runs on its FFI build when the app has it', () {
    packages(['fp_sdk', 'sqflite']);
    expect(headlessNote(app), contains('sqflite_common_ffi'));
    packages(['fp_sdk', 'sqflite', 'sqflite_common_ffi']);
    expect(headlessNote(app), isNull);
    launchCommandFor(app, device: 'headless');
    expect(entrypoint(), contains('databaseFactoryFfi'));
  });
}
