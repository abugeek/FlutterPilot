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

  String entrypoint([String target = 'lib/main.dart']) =>
      File(headlessEntrypointFile(app, target)).readAsStringSync();

  setUp(() {
    app = Directory.systemTemp.createTempSync('fp_headless_');
    File('${app.path}/pubspec.yaml').writeAsStringSync('name: shop\n');
    File('${app.path}/lib/main.dart').createSync(recursive: true);
  });
  tearDown(() => app.deleteSync(recursive: true));

  test('tester path uses the host architecture and macOS universal build', () {
    expect(headlessEngine('macos', 'macos_arm64'), 'darwin-x64');
    expect(headlessEngine('windows', 'windows_arm64'), 'windows-arm64');
    expect(headlessEngine('windows', 'windows_x64'), 'windows-x64');
    expect(headlessEngine('linux', 'linux_arm64'), 'linux-arm64');
    expect(headlessEngine('linux', 'linux_riscv64'), 'linux-riscv64');
  });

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
    expect(command.command, [
      headlessFlag,
      p.relative(headlessEntrypointFile(app), from: app.path),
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

  test('the private Foundation cache directory is ready for file writes', () {
    final env = headlessEnvironment(app, 'headless');
    final home = env['CFFIXED_USER_HOME'] ?? env['FLUTTERPILOT_DATA_DIR']!;
    final file = File(p.join(home, 'Library', 'Caches', 'database.db'));
    file.createSync();
    expect(file.existsSync(), isTrue);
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
      p.relative(
        headlessEntrypointFile(app, 'tool/pilot.dart'),
        from: app.path,
      ),
    ]);
    expect(
      entrypoint('tool/pilot.dart'),
      contains("import '../../tool/pilot.dart' as app;"),
    );
  });

  test('direct launch.json reuses the build and forwards all defines', () {
    packages(['fp_sdk']);
    final file = File('${app.path}/flutterpilot/launch.json')
      ..createSync(recursive: true);
    void config(List<String> options) => file.writeAsStringSync(
      jsonEncode({
        'command': [
          'flutter',
          'run',
          '-d',
          r'${device}',
          '--target=lib/dev.dart',
          ...options,
        ],
      }),
    );
    config(['--no-pub', '--dart-define=STORE=East', '-D', 'NAME=a,b=c']);
    final run = launchCommandFor(app, device: 'headless');
    expect(run.command, [
      headlessFlag,
      p.relative(headlessEntrypointFile(app, 'lib/dev.dart'), from: app.path),
      'STORE=East',
      'NAME=a,b=c',
    ]);
    expect(run.fromConfig, isTrue);
    writeHeadlessEntrypoint(app, 'lib/main.dart');
    expect(entrypoint(), contains('package:shop/main.dart'));
    expect(entrypoint('lib/dev.dart'), contains('package:shop/dev.dart'));
    expect(
      headlessTarget(headlessEntrypointFile(app, 'lib/dev.dart')),
      'package:shop/dev.dart',
    );
    config(['--flavor', 'night']);
    expect(launchCommandFor(app, device: 'headless').command.take(6), [
      'flutter',
      'run',
      '-d',
      'flutter-tester',
      '--flavor',
      'night',
    ]);
  });

  test('Foundation native interop uses the two channel clients', () {
    packages(['fp_sdk', 'shared_preferences_foundation']);
    expect(
      headlessEntrypoint(app, 'lib/main.dart'),
      isNot(contains('UserDefaultsApi')),
    );
    File(
      '${app.path}/pkgs/shared_preferences_foundation/lib/src/messages.native_interop.g.dart',
    ).createSync(recursive: true);
    final source = headlessEntrypoint(app, 'lib/main.dart');
    for (final api in ['LegacyUserDefaultsApi()', 'api: UserDefaultsApi()']) {
      expect(source, Platform.isMacOS ? contains(api) : isNot(contains(api)));
    }
  });

  test('workspace neighbors cannot enable or hide sqflite setup', () {
    packages(['fp_sdk', 'sqflite', 'sqflite_common_ffi']);
    final graph = File('${app.path}/.dart_tool/package_graph.json');
    void resolve(List<String> deps, List<String> dev) {
      graph.writeAsStringSync(
        jsonEncode({
          'roots': ['shop', 'other'],
          'packages': [
            {
              'name': 'shop',
              'dependencies': ['fp_sdk', ...deps],
              'devDependencies': dev,
            },
            {
              'name': 'other',
              'dependencies': ['sqflite', 'sqflite_common_ffi'],
            },
            {
              'name': 'store',
              'dependencies': ['sqflite'],
            },
          ],
        }),
      );
    }

    resolve([], []);
    expect(headlessNote(app), isNull);
    expect(
      headlessEntrypoint(app, 'lib/main.dart'),
      isNot(contains('sqflite')),
    );
    resolve(['store'], []);
    expect(headlessNote(app), contains('sqflite_common_ffi'));
    resolve(['store'], ['sqflite_common_ffi']);
    expect(headlessNote(app), isNull);
    expect(
      headlessEntrypoint(app, 'lib/main.dart'),
      contains('databaseFactoryFfi'),
    );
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

  test('script cleanup keeps unrelated and concurrently built kernels', () {
    final temp = Directory(p.join(app.path, 'temp'));
    Directory build(String name, String output) {
      final dir = Directory(
        p.join(app.path, '.dart_tool', 'flutter_build', name * 32),
      );
      File(p.join(dir.path, 'copy_flutter_bundle.stamp'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'outputs': [p.join(output, 'kernel_blob.bin')],
          }),
        );
      return dir;
    }

    final own = build(
      'a',
      p.join(temp.path, 'flutter_tools.x', 'flutter_tester.y'),
    );
    final other = build('b', p.join('${temp.path}2', 'flutter_tester.y'));
    final stable = build('c', p.join(temp.path, 'bundle'));
    final broken = build('d', p.join(temp.path, 'flutter_tester.y'));
    File(
      p.join(broken.path, 'copy_flutter_bundle.stamp'),
    ).writeAsStringSync('{');
    cleanTesterBuild(app, temp);
    expect(own.existsSync(), isFalse);
    for (final dir in [other, stable, broken]) {
      expect(dir.existsSync(), isTrue);
    }
  });

  test('live shell sees a private snapshot and releases it on exit', () async {
    packages(['fp_sdk', 'flutter']);
    final bin = p.join(app.path, 'bin');
    final engine = Platform.isMacOS
        ? 'darwin-x64'
        : Platform.version.contains('arm64')
        ? 'linux-arm64'
        : 'linux-x64';
    void script(String path, String body) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n$body\n');
      expect(Process.runSync('chmod', ['+x', path]).exitCode, 0);
    }

    final bundle =
        File('${app.path}/.dart_tool/flutterpilot/bundle/kernel_blob.bin')
          ..createSync(recursive: true)
          ..writeAsStringSync('bundle');
    script(p.join(bin, 'flutter'), r'echo "$@"');
    script(
      p.join(bin, 'cache/artifacts/engine', engine, 'flutter_tester'),
      r'''echo "$TMPDIR" > shell-temp
for arg in "$@"; do
  case "$arg" in --flutter-assets-dir=*) assets=${arg#*=} ;; esac
done
echo "$assets" > shell-assets
echo newer > .dart_tool/flutterpilot/bundle/kernel_blob.bin
test "$(cat "$assets/kernel_blob.bin")" = bundle || exit 18
exit 17''',
    );
    final data = headlessData(app, 'headless');
    final store = File('$data/plugins.bin')..createSync(recursive: true);
    expect(
      await superviseLaunch([
        '--slot=headless',
        app.path,
        headlessFlag,
        writeHeadlessEntrypoint(app, 'lib/main.dart'),
        'STORE=East',
      ]),
      17,
    );
    final log = File(
      '${app.path}/${launchFileFor(launchLogFile, 'headless')}',
    ).readAsStringSync();
    expect(
      log,
      contains('-dDartDefines=${base64Encode(utf8.encode('STORE=East'))}'),
    );
    expect(launchExitCodeIn(log), 17);
    final temp = File(p.join(app.path, 'shell-temp')).readAsStringSync().trim();
    expect(p.basename(temp), startsWith('fp_tester.'));
    expect(Directory(temp).existsSync(), isFalse);
    final assets = File(
      p.join(app.path, 'shell-assets'),
    ).readAsStringSync().trim();
    expect(Directory(assets).existsSync(), isFalse);
    expect(store.existsSync(), isTrue);
    expect(bundle.readAsStringSync().trim(), 'newer');
  }, skip: Platform.isWindows);

  test('sqflite runs on its FFI build when the app has it', () {
    packages(['fp_sdk', 'sqflite']);
    expect(headlessNote(app), contains('sqflite_common_ffi'));
    packages(['fp_sdk', 'sqflite', 'sqflite_common_ffi']);
    expect(headlessNote(app), isNull);
    launchCommandFor(app, device: 'headless');
    expect(entrypoint(), contains('databaseFactoryFfi'));
  });
}
