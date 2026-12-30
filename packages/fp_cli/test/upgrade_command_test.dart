import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:flutterpilot_cli/flutterpilot_cli.dart';
import 'package:flutterpilot_cli/src/checkout.dart';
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
    Checkout? checkout,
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
              checkout: checkout,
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
        containsAllInOrder(['flutterpilot_cli:fp', 'upgrade', '--installed']),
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

  // Field case: a team's configs start "fp_server" by name. An update wrote
  // one machine's path into all of them, or left the old server running.
  group('a config that names the server without a path', () {
    late Directory bin;
    late File server;
    late File built;
    const config = '{"mcpServers":{"flutterpilot":{"command":"fp_server"}}}';

    String? update() => McpInstallCommand.updateLaunch(
      app.path,
      McpClient.claude,
      (command: built.path, args: const []),
      path: bin.path,
    );

    setUp(() {
      file('.mcp.json').writeAsStringSync(config);
      bin = Directory(p.join(app.path, 'bin'))..createSync();
      server = File(p.join(bin.path, 'fp_server'))..writeAsStringSync('old');
      built = File(p.join(app.path, 'built'))..writeAsStringSync('new');
    });
    tearDown(() => expect(file('.mcp.json').readAsStringSync(), config));

    test('keeps it, and the server there is replaced once', () {
      expect(update(), contains('starts by name'));
      expect(server.readAsStringSync(), 'new');
      expect(bin.listSync(), hasLength(1));
      expect(update(), isNull);
    });

    // Field case: Codex splits a long list over lines; its server, under the
    // older name, was then neither checked nor updated.
    test('in a Codex config with its args over several lines', () {
      const toml =
          '[mcp_servers.dart]\ncommand = "dart"\nargs = [\n    "mcp-server",\n]'
          '\n\n[mcp_servers.flutterpilot]\ncommand = "flutterpilot_server"\n'
          'args = [\n    # this folder\n    "-p",\n    ".",\n]\n';
      file('.codex/config.toml')
        ..createSync(recursive: true)
        ..writeAsStringSync(toml);
      final old = File(p.join(bin.path, 'flutterpilot_server'))
        ..writeAsStringSync('older');
      expect(
        McpInstallCommand.installedLaunch(app.path, McpClient.codex)?.args,
        ['-p', '.'],
      );
      expect(McpInstallCommand.serversByName(app.path, path: bin.path), {
        'fp_server': server.path,
        'flutterpilot_server': old.path,
      });
      McpInstallCommand.updateLaunch(app.path, McpClient.codex, (
        command: built.path,
        args: const [],
      ), path: bin.path);
      expect(old.readAsStringSync(), 'new');
      expect(file('.codex/config.toml').readAsStringSync(), toml);
    });

    test('a script of that name is left alone', () {
      server.writeAsStringSync('#!/bin/sh\nexec dart run x');
      expect(update(), isNull);
      expect(server.readAsStringSync(), startsWith('#!'));
    });

    test('a link to the built server stays a link', () {
      server.deleteSync();
      Link(server.path).createSync(built.path);
      expect(update(), isNull);
      expect(FileSystemEntity.isLinkSync(server.path), isTrue);
    }, testOn: '!windows');
  });

  group('a CLI from a checkout', () {
    late Directory repo;
    late String first;

    String run(List<String> args) {
      final result = Process.runSync('git', [
        '-C',
        repo.path,
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@example.com',
        '-c',
        'commit.gpgsign=false',
        ...args,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return '${result.stdout}'.trim();
    }

    String commit(String path, String text) {
      File(p.join(repo.path, path))
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
      run(['add', '-A']);
      run(['commit', '-qm', text]);
      return run(['rev-parse', 'HEAD']);
    }

    setUp(() {
      repo = Directory.systemTemp.createTempSync('fp_checkout_');
      run(['init', '-q']);
      first = commit('packages/fp_sdk/lib/a.dart', 'one');
      file('pubspec.yaml').writeAsStringSync(gitPubspec(first));
      file('pubspec.lock').writeAsStringSync(lock(first));
    });
    tearDown(() => repo.deleteSync(recursive: true));

    test('counts only what changes the app', () async {
      final checkout = Checkout(repo.path);
      commit('docs/a.md', 'docs');
      expect(await checkout.changesSince(first), 0);
      commit('packages/fp_sdk/lib/a.dart', 'two');
      expect(await checkout.changesSince(first), 1);
      expect(await checkout.changesSince(oldCommit), isNull);
    });

    test('moves the app to its commit once that is pushed', () async {
      final second = commit('packages/fp_sdk/lib/a.dart', 'two');
      final checkout = Checkout(repo.path);
      const install = CliInstall.checkout();
      await upgrade(install, checkout: checkout);
      expect(file('pubspec.yaml').readAsStringSync(), gitPubspec(first));
      expect(flutter, isEmpty);

      run(['update-ref', 'refs/remotes/origin/main', second]);
      await upgrade(install, checkout: checkout);
      expect(file('pubspec.yaml').readAsStringSync(), contains(second));
      expect(flutter, hasLength(1));
    });
  });

  group('where the CLI came from', () {
    String cliLock(String source, String about) =>
        'packages:\n  flutterpilot_cli:\n    source: $source\n    version: "0.4.0"\n'
        '    description:\n$about';

    test('pub.dev', () {
      final found = CliInstall.fromLock(
        cliLock('hosted', '      name: flutterpilot_cli\n'),
      )!;
      expect(found.origin, CliOrigin.hosted);
      expect(found.version, '0.4.0');
      expect(found.activateArgs, [
        'pub',
        'global',
        'activate',
        'flutterpilot_cli',
      ]);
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
        at(
          r'C:\c\hosted\pub.dev\flutterpilot_cli-0.4.0\lib\flutterpilot_cli.dart',
        ),
        CliOrigin.hosted,
      );
      expect(
        at(
          '/c/git/FlutterPilot-$oldCommit/packages/fp_cli/lib/flutterpilot_cli.dart',
        ),
        CliOrigin.git,
      );
      expect(
        at('/src/FlutterPilot/packages/fp_cli/lib/flutterpilot_cli.dart'),
        CliOrigin.checkout,
      );
    });
  });
}
