import 'dart:io';
import 'package:args/command_runner.dart';
import 'package:flutterpilot_cli/flutterpilot_cli.dart';
import 'package:flutterpilot_cli/src/app_wiring.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// `init` without a network: pub.dev has everything, `flutter pub get` works.
InitCommand testInit({
  FlutterRunner? flutter,
  CliInstall install = const CliInstall.hosted(flutterpilotVersion),
  Set<String>? missing = const {},
  bool breaks = false,
}) => InitCommand(
  flutter: flutter ?? (_, _) async => (ok: true, output: ''),
  install: () async => install,
  missing: (_) async => missing,
  breaks: (_, _, _, _) async => breaks,
);

void main() {
  group('InitCommand', () {
    late Directory tempDir;
    late CommandRunner<void> runner;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('flutterpilot_test_');
      runner = CommandRunner<void>('flutterpilot', '')..addCommand(testInit());
      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: my_sample_app
dependencies:
  flutter:
    sdk: flutter
  flutter_riverpod: ^2.5.1
  dio: ^5.4.3
''');
      Directory(p.join(tempDir.path, 'lib')).createSync();
      File(p.join(tempDir.path, 'lib', 'main.dart')).writeAsStringSync('''
import 'package:flutter/material.dart';

Future<void> main() async {
  runApp(const MyApp());
}
''');
    });

    tearDown(() => tempDir.deleteSync(recursive: true));

    test(
      'plugin constraints match the direct dependencies in the checkout',
      () {
        final expected = <String, String>{};
        for (final entry in appPlugins.entries) {
          final manifest = File(
            p.join('..', 'plugins', entry.value.$1, 'pubspec.yaml'),
          );
          final deps =
              loadYaml(manifest.readAsStringSync())['dependencies'] as Map;
          if (deps.containsKey(entry.key))
            expected[entry.key] = deps[entry.key] as String;
        }
        expect(pluginConstraints, expected);
      },
    );

    test(
      'init and doctor skip an incompatible optional router without changing the app constraint',
      () async {
        final file = File(p.join(tempDir.path, 'pubspec.yaml'));
        file.writeAsStringSync('''name: open_dev
dependencies:
  go_router: ^13.2.1
  dio: ^5.4.1
''');
        final output = StringBuffer();
        final sink = _Capture(output);
        await IOOverrides.runZoned(
          () => runner.run(['init', '-p', tempDir.path, '--source', 'git']),
          stdout: () => sink,
        );
        final deps = loadYaml(file.readAsStringSync())['dependencies'] as Map;
        expect(deps['go_router'], '^13.2.1');
        expect(deps, isNot(contains('fp_gorouter')));
        expect(deps, contains('fp_sdk'));
        expect(deps, contains('fp_dio'));
        expect(output.toString(), contains('fp_gorouter requires go_router'));
        final warning = DoctorCommand.checkProject(
          tempDir.path,
        ).singleWhere((c) => c.title.contains('fp_gorouter'));
        expect(warning.warn, isTrue);
        expect(warning.title, contains('^13.2.1'));
        expect(warning.fix, isNot(contains('flutterpilot init')));
      },
    );

    test(
      'keeps an existing plugin source even when its range conflicts',
      () async {
        final file = File(p.join(tempDir.path, 'pubspec.yaml'));
        file.writeAsStringSync('''name: pinned
dependencies:
  go_router: ^13.2.1
  fp_gorouter:
    path: ../custom
''');
        await runner.run(['init', '-p', tempDir.path, '--source', 'git']);
        final deps = loadYaml(file.readAsStringSync())['dependencies'] as Map;
        expect(deps['fp_gorouter'], {'path': '../custom'});
      },
    );

    test(
      'checks disjoint ranges and defers overrides and custom sources to pub',
      () {
        Map<String, String> check(Object dep, {bool override = false}) =>
            pluginConflicts({
              'dependencies': {'go_router': dep},
              if (override) 'dependency_overrides': {'go_router': 'any'},
            });
        expect(check('^14.0.0'), isEmpty);
        expect(check('14.8.0'), isEmpty);
        expect(check('19.0.0'), contains('fp_gorouter'));
        expect(check('any'), isEmpty);
        expect(check('^13.2.1', override: true), isEmpty);
        expect(check({'path': '../router'}), isEmpty);
        expect(
          check({'hosted': 'https://pub.dev', 'version': '^13.2.1'}),
          contains('fp_gorouter'),
        );
        expect(
          pluginConflicts({
            'dependencies': {
              'firebase_auth': '^4.0.0',
              'cloud_firestore': '^6.0.0',
            },
          }),
          contains('fp_firebase'),
        );
      },
    );

    Future<String> output(InitCommand init, [List<String> args = const []]) {
      final out = StringBuffer();
      final sink = _Capture(out);
      return IOOverrides.runZoned(
        () async {
          await (CommandRunner<void>(
            'fp',
            '',
          )..addCommand(init)).run(['init', '-p', tempDir.path, ...args]);
          return out.toString();
        },
        stdout: () => sink,
        stderr: () => sink,
      );
    }

    String pubspec() =>
        File(p.join(tempDir.path, 'pubspec.yaml')).readAsStringSync();
    String mainDart() =>
        File(p.join(tempDir.path, 'lib', 'main.dart')).readAsStringSync();
    YamlMap deps() => (loadYaml(pubspec()) as YamlMap)['dependencies'];

    test(
      'async preferences do not prompt registration of an empty legacy cache',
      () async {
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample
dependencies:
  shared_preferences: ^2.5.0
''');
        final main = File(p.join(tempDir.path, 'lib', 'main.dart'))
          ..writeAsStringSync('void main() { SharedPreferencesAsync(); }');
        final note = await output(testInit());
        expect(
          note,
          contains('verify SharedPreferencesAsync through the app UI'),
        );
        expect(note, isNot(contains('SharedPreferences.getInstance')));
        expect(deps(), isNot(contains('fp_shared_preferences')));
        final check = DoctorCommand.checkProject(
          tempDir.path,
        ).singleWhere((c) => c.title.contains('SharedPreferencesAsync'));
        expect(check.warn, isTrue);
        expect(check.fix, isNull);

        main.writeAsStringSync(
          'void legacy() { SharedPreferences.getInstance(); }',
          mode: FileMode.append,
        );
        await output(testInit());
        expect(deps(), contains('fp_shared_preferences'));
      },
    );

    test('a non-app workspace root is refused before editing', () async {
      final file = File(p.join(tempDir.path, 'pubspec.yaml'))
        ..writeAsStringSync('name: samples\nworkspace: [shop]\n');
      final before = file.readAsStringSync();
      final message = await output(testInit());
      expect(exitCode, 1);
      exitCode = 0;
      expect(message.trim().split('\n'), [
        contains('run fp init in the app folder'),
      ]);
      expect(pubspec(), before);
    });

    test('workspace members share one matching checkout override', () async {
      final root = tempDir;
      File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('''
name: samples
environment:
  sdk: ^3.11.0
workspace: [shop, nested/cart]
''');
      final checkout = p.normalize(p.absolute('..', '..'));
      final args = ['--local', checkout];
      const members = ['shop', 'nested/cart'];
      try {
        for (final name in members) {
          tempDir = Directory(p.join(root.path, name))
            ..createSync(recursive: true);
          File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: ${p.basename(tempDir.path)}
environment:
  sdk: ^3.11.0
resolution: workspace
dependencies:
  flutter:
    sdk: flutter
  go_router: ^16.0.0
''');
        }
        for (final name in members) {
          tempDir = Directory(p.join(root.path, name));
          await output(testInit(), args);
          expect(deps(), contains('fp_gorouter'));
          expect(pubspec().contains('dependency_overrides:'), name == 'shop');
        }
        final before = pubspec();
        final refusal = await output(testInit(), ['--source', 'git']);
        expect(exitCode, 1);
        exitCode = 0;
        expect(refusal, contains('workspace fp_sdk override'));
        expect(pubspec(), before);
      } finally {
        tempDir = root;
      }
    });

    test('wires what it can and a second run changes nothing', () async {
      final first = await output(testInit());
      expect(first, contains('✅ Updated pubspec.yaml.'));
      expect(first, contains('✅ Wired fp_dio in lib/main.dart.'));
      // Which Dio to hook, and where the ProviderScope is, only the app knows.
      expect(first, contains('dio.interceptors.add(DioPilotInterceptor())'));
      expect(first, contains('fp_riverpod:  '));
      expect(mainDart(), contains('DioPilotInterceptor.register();'));
      final before = (pubspec(), mainDart());
      final second = await output(testInit());
      expect((pubspec(), mainDart()), before);
      expect(second, contains('pubspec.yaml already has FlutterPilot'));
      expect(second, isNot(contains('Wired')));
    });

    group('where the packages come from', () {
      const commit = 'a702001211db8ce1b13bd4a8d27baaa6029bc4af';

      test('pub.dev when it has them all', () async {
        await output(testInit());
        expect(deps()['fp_sdk'], '^$flutterpilotVersion');
      });

      test('git for all when pub.dev lacks one', () async {
        final out = await output(testInit(missing: {'fp_dio'}));
        expect(out, contains('pub.dev has no fp_dio'));
        expect(deps()['fp_sdk']['git']['ref'], 'main');
        expect(deps()['fp_dio']['git'], isNotNull);
      });

      test('git when pub.dev does not answer', () async {
        await output(testInit(missing: null));
        expect(deps()['fp_sdk']['git'], isNotNull);
      });

      test('the repository and branch the CLI came from', () async {
        const fork = 'https://example.com/fork.git';
        await output(
          testInit(
            install: const CliInstall.git(
              url: fork,
              commit: commit,
              ref: 'next',
            ),
          ),
        );
        expect(deps()['fp_sdk']['git']['url'], fork);
        expect(deps()['fp_sdk']['git']['ref'], 'next');
      });

      test('what the app uses already, on a second run', () async {
        await output(testInit(), ['--ref', 'v9']);
        await output(testInit());
        expect(deps()['fp_sdk']['git']['ref'], 'v9');
      });
    });

    test('an edit that does not compile is taken back', () async {
      final before = mainDart();
      final out = await output(testInit(breaks: true));
      expect(mainDart(), before);
      expect(out, contains('do not compile'));
      expect(out, isNot(contains('✅ Wired')));
    });

    group('flutter pub get', () {
      test(
        'a plugin it cannot resolve is left out, the rest is set up',
        () async {
          final out = await output(
            testInit(
              flutter: (_, _) async => pubspec().contains('fp_dio')
                  ? (ok: false, output: 'Because app depends on fp_dio any…')
                  : (ok: true, output: ''),
            ),
          );
          expect(out, contains('Left out fp_dio'));
          expect(deps().keys, containsAll(['fp_sdk', 'fp_riverpod']));
          expect(deps().containsKey('fp_dio'), isFalse);
          expect(mainDart(), contains('FlutterPilot.initialize();'));
          expect(mainDart(), isNot(contains('DioPilotInterceptor')));
        },
      );

      for (final (why, message) in [
        ('offline', 'Got socket error trying to find package fp_dio'),
        ('the app itself does not resolve', 'version solving failed.'),
      ]) {
        test('$why: the app is as it was', () async {
          final before = (pubspec(), mainDart());
          final out = await output(
            testInit(flutter: (_, _) async => (ok: false, output: message)),
          );
          expect(exitCode, 1);
          exitCode = 0;
          expect(out, contains(message));
          expect((pubspec(), mainDart()), before);
        });
      }

      test('--no-pub does not run it, and says to', () async {
        final out = await output(
          testInit(flutter: (_, _) => throw StateError('ran')),
          ['--no-pub'],
        );
        expect(out, contains('1. flutter pub get'));
      });
    });

    test('adds the Firebase plugin for Auth/Firestore, not firebase_core '
        'alone', () async {
      Future<YamlMap> depsFor(String firebaseDeps) async {
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: my_sample_app
dependencies:
  flutter:
    sdk: flutter
$firebaseDeps''');
        await runner.run(['init', '-p', tempDir.path, '--source', 'git']);
        final pubspec = File(p.join(tempDir.path, 'pubspec.yaml'));
        return (loadYaml(pubspec.readAsStringSync()) as YamlMap)['dependencies']
            as YamlMap;
      }

      expect(
        (await depsFor(
          '  firebase_core: ^4.0.0\n  firebase_analytics: ^12.0.0\n',
        )).containsKey('fp_firebase'),
        isFalse,
      );
      expect(
        (await depsFor(
          '  firebase_core: ^4.0.0\n  cloud_firestore: ^6.0.0\n',
        )).containsKey('fp_firebase'),
        isTrue,
      );
    });

    test('fails with UsageException when pubspec.yaml is missing', () {
      final empty = Directory.systemTemp.createTempSync('fp_empty_');
      addTearDown(() => empty.deleteSync(recursive: true));
      expect(
        runner.run(['init', '-p', empty.path]),
        throwsA(isA<UsageException>()),
      );
    });

    test('hosted: this release from pub.dev, and no sdk override', () async {
      // An earlier git init left an override; hosted packages don't need it.
      await runner.run(['init', '-p', tempDir.path, '--source', 'git']);
      await runner.run(['init', '-p', tempDir.path, '--source', 'hosted']);
      final yaml =
          loadYaml(
                File(p.join(tempDir.path, 'pubspec.yaml')).readAsStringSync(),
              )
              as YamlMap;
      final deps = yaml['dependencies'] as YamlMap;
      expect(deps['fp_sdk'], '^$flutterpilotVersion');
      expect(deps['fp_dio'], '^$flutterpilotVersion');
      expect(yaml['dependency_overrides'], isNull);
    });

    test('flutterpilotVersion matches pubspec.yaml', () {
      final pubspec =
          loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
      expect(flutterpilotVersion, pubspec['version']);
    });

    test(
      'adds git deps for sdk + detected plugins and overrides the sdk',
      () async {
        await runner.run(['init', '-p', tempDir.path, '--source', 'git']);
        final yaml =
            loadYaml(
                  File(p.join(tempDir.path, 'pubspec.yaml')).readAsStringSync(),
                )
                as YamlMap;
        final deps = yaml['dependencies'] as YamlMap;

        expect(deps['fp_sdk']['git']['path'], 'packages/fp_sdk');
        expect(deps['fp_dio']['git']['path'], 'packages/plugins/fp_dio');
        expect(deps['fp_riverpod'], isNotNull);
        expect(deps.containsKey('fp_bloc'), isFalse);
        expect(yaml['dev_dependencies'], isNull);
        expect(yaml['dependency_overrides']['fp_sdk']['git'], isNotNull);

        final main = File(
          p.join(tempDir.path, 'lib', 'main.dart'),
        ).readAsStringSync();
        expect(main, contains("import 'package:fp_sdk/fp_sdk.dart';"));
        expect(
          main,
          contains(
            'async {\n  FlutterPilot.initialize();\n  WidgetsFlutterBinding.ensureInitialized();',
          ),
        );
      },
    );

    test('--local uses relative path deps', () async {
      final repoRoot = p.normalize(p.join(Directory.current.path, '..', '..'));
      await runner.run(['init', '-p', tempDir.path, '--local', repoRoot]);
      final yaml =
          loadYaml(
                File(p.join(tempDir.path, 'pubspec.yaml')).readAsStringSync(),
              )
              as YamlMap;
      final sdkPath = yaml['dependencies']['fp_sdk']['path'] as String;
      expect(
        p.normalize(p.join(tempDir.path, sdkPath)),
        p.join(repoRoot, 'packages', 'fp_sdk'),
      );
      // The path goes into a committed file: a Windows `..\FlutterPilot\…`
      // trips the path_not_posix lint in an app that enables it (#326).
      expect(sdkPath, isNot(contains(r'\')));
    });

    test('relativePosix writes every separator as /', () {
      final app = p.join(Directory.systemTemp.path, 'app');
      final repo = p.join(Directory.systemTemp.path, 'repo');
      final path = InitCommand.relativePosix(
        p.join(repo, 'packages', 'fp_sdk'),
        from: app,
      );
      expect(path, endsWith('/packages/fp_sdk'));
      expect(path, isNot(contains(r'\')));
    });

    test('patchMain is idempotent', () {
      final once = withInitialize('void main() {\n  runApp(App());\n}\n')!;
      expect(withInitialize(once), once);
      expect(withInitialize('// no entrypoint'), isNull);
    });

    test(
      'patches main.dart with FlutterPilot.initialize and NavigationTracker',
      () async {
        final pubspec = File(p.join(tempDir.path, 'pubspec.yaml'));
        pubspec.writeAsStringSync('''
name: my_sample_app
dependencies:
  flutter:
    sdk: flutter
''');

        final libDir = Directory(p.join(tempDir.path, 'lib'))..createSync();
        final mainFile = File(p.join(libDir.path, 'main.dart'));
        mainFile.writeAsStringSync('''
import 'package:flutter/material.dart';

void main() {
  runApp(const MaterialApp(home: Scaffold()));
}
''');

        final runner = CommandRunner<void>('flutterpilot', 'CLI')
          ..addCommand(testInit());
        await runner.run(['init', '-p', tempDir.path, '--source', 'git']);

        final mainContent = mainFile.readAsStringSync();
        expect(mainContent.contains('FlutterPilot.initialize();'), isTrue);
        expect(mainContent.contains('NavigationTracker()'), isTrue);
        // A non-const observer inside `const MaterialApp(` would not compile.
        expect(mainContent, isNot(contains('const MaterialApp')));
        // set_app_settings(locale/textScale) needs no wiring in the app.
        expect(mainContent, isNot(contains('ValueListenableBuilder')));
      },
    );

    test('addNavigationTracker extends existing observers, skips .router', () {
      expect(
        withNavigationTracker(
          'final a = MaterialApp(navigatorObservers: [MyObs()], home: X());',
        ),
        'final a = MaterialApp(navigatorObservers: [NavigationTracker(), MyObs()], home: X());',
      );
      const router = 'final a = MaterialApp.router(routerConfig: r);';
      expect(withNavigationTracker(router), router);
    });

    group('route tracking step', () {
      String step(
        String main, {
        bool added = false,
        bool before = false,
        bool goRouter = false,
      }) => InitCommand.routeTrackingStep(
        main,
        trackerAdded: added,
        trackedBefore: before,
        goRouter: goRouter,
      );

      test('says what init added, not "already wired"', () {
        expect(step('MaterialApp(', added: true), contains('added'));
        expect(step('MaterialApp(', added: true), isNot(contains('already')));
      });

      test('does not claim a Cupertino observer went into MaterialApp', () {
        final out = step('CupertinoApp(', added: true);
        expect(out, contains('navigatorObservers'));
        expect(out, isNot(contains('MaterialApp')));
      });

      test('an existing tracker is already wired', () {
        expect(
          step(
            'MaterialApp(navigatorObservers: [NavigationTracker()])',
            before: true,
          ),
          contains('already wired'),
        );
      });

      test('go_router points to its plugin, never "already wired"', () {
        final out = step(
          'MaterialApp.router(routerConfig: router)',
          goRouter: true,
        );
        expect(out, contains('fp_gorouter'));
        expect(out, isNot(contains('already wired')));
      });

      test('another .router app is told how routes are named', () {
        final out = step('MaterialApp.router(routerConfig: r)');
        expect(out, contains("can't take NavigationTracker"));
        expect(out, isNot(contains('already wired')));
      });

      test('no MaterialApp in main.dart asks to add the observer', () {
        expect(
          step('void main() => runApp(const App());'),
          contains('Add `navigatorObservers: [NavigationTracker()]`'),
        );
      });
    });

    test('patchMain handles arrow-bodied main', () {
      final out = withInitialize('void main() => runApp(const App());')!;
      expect(out, contains('FlutterPilot.initialize();'));
      expect(out, contains('runApp(const App());'));
      expect(out, isNot(contains('=>')));
    });

    test('imports go above the first one, once', () {
      const uri = 'package:fp_sdk/fp_sdk.dart';
      const app = "// Copyright\n\nimport 'dart:io';\n\nvoid main() {}\n";
      final out = withImports(app, [uri]);
      expect(
        out,
        "// Copyright\n\nimport '$uri';\nimport 'dart:io';\n\nvoid main() {}\n",
      );
      expect(withImports(out, [uri]), out);
      expect(
        withImports('void main() {}', [uri]),
        startsWith("import '$uri';"),
      );
    });

    test('patchMain reuses an existing ensureInitialized()', () {
      final out = withInitialize('''
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await setup();
  runApp(const App());
}
''')!;
      expect(
        'WidgetsFlutterBinding.ensureInitialized()'.allMatches(out).length,
        1,
      );
      expect(
        out,
        contains(
          'FlutterPilot.initialize();\n  WidgetsFlutterBinding.ensureInitialized();',
        ),
      );
    });
  });

  group('macOS network.client entitlement', () {
    const template = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.app-sandbox</key>
	<true/>
	<key>com.apple.security.network.server</key>
	<true/>
</dict>
</plist>
''';
    late Directory app;
    setUp(() => app = Directory.systemTemp.createTempSync('fp_ent_'));
    tearDown(() => app.deleteSync(recursive: true));

    test('is added before </dict> in the file\'s indentation', () {
      final out = InitCommand.withNetworkClient(template)!;
      expect(
        out,
        contains(
          '\t<key>com.apple.security.network.server</key>\n\t<true/>\n'
          '\t<key>com.apple.security.network.client</key>\n\t<true/>\n'
          '</dict>',
        ),
      );
    });

    test('an existing key is left alone, even false', () {
      final off = template.replaceFirst(
        '</dict>',
        '\t<key>com.apple.security.network.client</key>\n\t<false/>\n</dict>',
      );
      expect(InitCommand.withNetworkClient(off), off);
      final once = InitCommand.withNetworkClient(template)!;
      expect(InitCommand.withNetworkClient(once), once);
      expect(InitCommand.withNetworkClient('<plist/>'), isNull);
    });

    test('init adds it to both files when the app supports macOS', () async {
      File(p.join(app.path, 'pubspec.yaml')).writeAsStringSync(
        'name: a\ndependencies:\n  flutter:\n    sdk: flutter\n',
      );
      for (final f in ['DebugProfile', 'Release']) {
        File(p.join(app.path, 'macos', 'Runner', '$f.entitlements'))
          ..createSync(recursive: true)
          ..writeAsStringSync(template);
      }
      await (CommandRunner<void>('flutterpilot', '')..addCommand(testInit()))
          .run(['init', '-p', app.path, '--source', 'git']);
      for (final f in ['DebugProfile', 'Release']) {
        expect(
          File(
            p.join(app.path, 'macos', 'Runner', '$f.entitlements'),
          ).readAsStringSync(),
          contains('<key>com.apple.security.network.client</key>'),
        );
      }
    });

    test('the sandbox is turned off in DebugProfile only', () {
      final out = InitCommand.withoutSandbox(template);
      expect(
        out,
        contains('<key>com.apple.security.app-sandbox</key>\n\t<false/>'),
      );
      expect(InitCommand.withoutSandbox(out), out);

      for (final f in ['DebugProfile', 'Release']) {
        File(p.join(app.path, 'macos', 'Runner', '$f.entitlements'))
          ..createSync(recursive: true)
          ..writeAsStringSync(template);
      }
      InitCommand.addMacosNetworkClient(app.path);
      String read(String f) => File(
        p.join(app.path, 'macos', 'Runner', '$f.entitlements'),
      ).readAsStringSync();
      expect(read('DebugProfile'), contains('<false/>'));
      expect(read('DebugProfile'), contains('network.client'));
      expect(read('Release'), isNot(contains('<false/>')));
    });

    test('no macOS runner: nothing to do', () {
      expect(InitCommand.addMacosNetworkClient(app.path), isEmpty);
      expect(Directory(p.join(app.path, 'macos')).existsSync(), isFalse);
    });
  });
}

/// Collects what `init` prints.
class _Capture implements Stdout {
  _Capture(this._out);
  final StringBuffer _out;
  @override
  void writeln([Object? o = '']) => _out.writeln(o);
  @override
  void write(Object? o) => _out.write(o);
  @override
  dynamic noSuchMethod(Invocation i) => null;
}
