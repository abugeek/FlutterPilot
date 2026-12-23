import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:fp_cli/fp_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  const oldCommit = 'a702001211db8ce1b13bd4a8d27baaa6029bc4af';
  const newCommit = 'b802001211db8ce1b13bd4a8d27baaa6029bc4af';
  const git = CliInstall.git(url: flutterpilotRepo, commit: newCommit);
  const hosted = CliInstall.hosted(flutterpilotVersion);

  late Directory app;
  late List<List<String>> dart;
  late List<List<String>> flutter;
  var flutterWorks = true;

  File file(String path) => File(p.join(app.path, path));
  String lock(String commit) =>
      'packages:\n  fp_sdk:\n    source: git\n    version: "0.1.0"\n'
      '    description:\n      resolved-ref: $commit\n';

  setUp(() {
    app = Directory.systemTemp.createTempSync('fp_upgrade_');
    dart = [];
    flutter = [];
    flutterWorks = true;
  });
  tearDown(() {
    app.deleteSync(recursive: true);
    exitCode = 0;
  });

  Future<void> upgrade(
    CliInstall install, {
    Newer newer = Newer.none,
    List<String> args = const [],
  }) =>
      (CommandRunner<void>('fp', '')..addCommand(
            UpgradeCommand(
              install: () async => install,
              newer: (_) async => newer,
              dart: (args) async {
                dart.add(args);
                return 0;
              },
              flutter: (_, args) async {
                flutter.add(args);
                file('pubspec.lock').writeAsStringSync(lock(newCommit));
                return (ok: flutterWorks, output: 'version solving failed');
              },
              server: (_) async =>
                  (command: '/new/fp_server', args: <String>[]),
            ),
          ))
          .run(['upgrade', '-p', app.path, ...args]);

  test(
    'a newer CLI is installed from its source and finishes the job',
    () async {
      await upgrade(git, newer: const Newer('c902001'));
      expect(dart.first, containsAllInOrder(['activate', '--source', 'git']));
      expect(
        dart.last,
        containsAllInOrder(['fp_cli:fp', 'upgrade', '--installed']),
      );
      expect(flutter, isEmpty);
    },
  );

  test('--check and being offline change nothing', () async {
    file('pubspec.yaml').writeAsStringSync('dependencies:\n  fp_sdk: ^0.0.1\n');
    await upgrade(hosted, newer: const Newer('9.9.9'), args: ['--check']);
    expect(exitCode, 0);
    await upgrade(hosted, newer: Newer.unknown);
    expect(exitCode, 1);
    expect([...dart, ...flutter], isEmpty);
    expect(file('pubspec.yaml').readAsStringSync(), contains('^0.0.1'));
  });

  test('hosted packages move to this release, other ones stay', () async {
    file('pubspec.yaml').writeAsStringSync(
      'dependencies:\n  dio: ^5.0.0 # keep\n  fp_sdk: ^0.0.1\n  fp_dio: ^0.0.1\n',
    );
    await upgrade(hosted);
    expect(
      file('pubspec.yaml').readAsStringSync(),
      'dependencies:\n  dio: ^5.0.0 # keep\n  fp_sdk: ^$flutterpilotVersion\n'
      '  fp_dio: ^$flutterpilotVersion\n',
    );
    expect(flutter, [
      ['pub', 'upgrade', 'fp_sdk', 'fp_dio'],
    ]);
  });

  test('with a CLI from git, hosted packages move to git', () async {
    file(
      'pubspec.yaml',
    ).writeAsStringSync('dependencies:\n  fp_sdk: ^0.1.0\n  fp_dio: ^0.1.0\n');
    await upgrade(git);
    final yaml = loadYaml(file('pubspec.yaml').readAsStringSync());
    expect(
      yaml['dependencies']['fp_dio']['git']['path'],
      'packages/plugins/fp_dio',
    );
    expect(yaml['dependencies']['fp_sdk']['git']['ref'], 'main');
    expect(
      yaml['dependency_overrides']['fp_sdk'],
      yaml['dependencies']['fp_sdk'],
    );
  });

  String gitPubspec(String ref) =>
      'dependencies:\n  fp_sdk:\n    git:\n      url: $flutterpilotRepo\n'
      '      path: packages/fp_sdk\n      ref: $ref\n';

  test('a git branch stays, one commit moves with the CLI', () async {
    file('pubspec.yaml').writeAsStringSync(gitPubspec('main'));
    await upgrade(git);
    expect(file('pubspec.yaml').readAsStringSync(), gitPubspec('main'));
    file('pubspec.yaml').writeAsStringSync(gitPubspec(oldCommit));
    await upgrade(git);
    expect(file('pubspec.yaml').readAsStringSync(), gitPubspec(newCommit));
  });

  test('a failed update leaves the app as it was', () async {
    file('pubspec.yaml').writeAsStringSync(gitPubspec(oldCommit));
    file('pubspec.lock').writeAsStringSync(lock(oldCommit));
    flutterWorks = false;
    await upgrade(git);
    expect(exitCode, 1);
    expect(file('pubspec.yaml').readAsStringSync(), gitPubspec(oldCommit));
    expect(file('pubspec.lock').readAsStringSync(), lock(oldCommit));
  });

  test('client configs start the new server and keep their options', () async {
    file('pubspec.yaml').writeAsStringSync('name: a\n');
    file('.mcp.json').writeAsStringSync(
      jsonEncode({
        'mcpServers': {
          'other': {'command': 'x'},
          'flutterpilot': {
            'command': '/sdk/dart',
            'args': [
              'run',
              '/old/fp_server.dart',
              '--tools',
              'core',
              '-p',
              '/a',
            ],
            'env': {'A': 'b'},
          },
        },
      }),
    );
    await upgrade(hosted);
    expect(jsonDecode(file('.mcp.json').readAsStringSync())['mcpServers'], {
      'other': {'command': 'x'},
      'flutterpilot': {
        'command': '/new/fp_server',
        'args': ['--tools', 'core', '-p', '/a'],
        'env': {'A': 'b'},
      },
    });
    // Only the clients that had it.
    expect(file('.cursor/mcp.json').existsSync(), isFalse);
  });

  group('where the CLI came from', () {
    String cliLock(String source, String about) =>
        'packages:\n  fp_cli:\n    source: $source\n    version: "0.4.0"\n'
        '    description:\n$about';

    test('pub.dev', () {
      final found = CliInstall.fromLock(
        cliLock('hosted', '      name: fp_cli\n'),
      )!;
      expect(found.origin, CliOrigin.hosted);
      expect(found.version, '0.4.0');
      expect(found.activateArgs, ['pub', 'global', 'activate', 'fp_cli']);
    });

    test('git, on a branch', () {
      final found = CliInstall.fromLock(
        cliLock(
          'git',
          '      url: "https://example.com/f.git"\n      ref: next\n'
              '      resolved-ref: $oldCommit\n',
        ),
      )!;
      expect(found.commit, oldCommit);
      expect(
        found.activateArgs,
        containsAllInOrder(['https://example.com/f.git', '--git-ref', 'next']),
      );
    });

    test('its branch is matched by its whole name', () {
      const refs =
          '1\tHEAD\n2\trefs/heads/a/main\n3\trefs/heads/main\n'
          '4\trefs/remotes/origin/HEAD\n5\trefs/tags/v1\n6\trefs/tags/v1^{}\n';
      expect(commitOf('HEAD', refs), '1');
      expect(commitOf('main', refs), '3');
      expect(commitOf('v1', refs), '6');
      expect(commitOf('gone', refs), isNull);
    });

    test('by its folder', () {
      CliOrigin at(String path) => CliInstall.fromPath(path).origin;
      expect(
        at(r'C:\c\hosted\pub.dev\fp_cli-0.4.0\lib\fp_cli.dart'),
        CliOrigin.hosted,
      );
      expect(
        at('/c/git/FlutterPilot-$oldCommit/packages/fp_cli/lib/fp_cli.dart'),
        CliOrigin.git,
      );
      expect(
        at('/src/FlutterPilot/packages/fp_cli/lib/fp_cli.dart'),
        CliOrigin.checkout,
      );
    });
  });
}
