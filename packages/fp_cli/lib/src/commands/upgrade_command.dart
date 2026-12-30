import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import '../checkout.dart';
import '../dart_sdk.dart';
import '../install_source.dart';
import '../version.dart';
import 'init_command.dart';
import 'mcp_command.dart';

/// Runs `dart [args]` with its output on the terminal; its exit code.
typedef DartRunner = Future<int> Function(List<String> args);

Future<int> _runDart(List<String> args) async => (await Process.start(
  dartExecutable,
  args,
  mode: ProcessStartMode.inheritStdio,
)).exitCode;

/// `fp upgrade`: the CLI, the server and the app's packages are three copies
/// of one release. This moves all of them, so none is left behind.
class UpgradeCommand extends Command<void> {
  UpgradeCommand({
    Future<CliInstall> Function()? install,
    Future<Newer> Function(CliInstall)? newer,
    DartRunner? dart,
    FlutterRunner? flutter,
    Future<ServerLaunch> Function(CliInstall)? server,
    Checkout? checkout,
  }) : _checkout = checkout,
       _install = install ?? CliInstall.detect,
       _newer = newer ?? ((install) => install.newer()),
       _dart = dart ?? _runDart,
       _flutter = flutter ?? runFlutter,
       _server =
           server ??
           ((install) => McpInstallCommand.installServer(install: install)) {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        help: 'The Flutter app whose packages to update too.',
        defaultsTo: '.',
      )
      ..addFlag(
        'check',
        negatable: false,
        help: 'Only say whether there is something newer.',
      )
      // The new CLI, started by the old one it has just replaced.
      ..addFlag('installed', negatable: false, hide: true);
  }

  final Future<CliInstall> Function() _install;
  final Future<Newer> Function(CliInstall) _newer;
  final DartRunner _dart;
  final FlutterRunner _flutter;
  final Future<ServerLaunch> Function(CliInstall) _server;
  final Checkout? _checkout;

  @override
  final String name = 'upgrade';

  @override
  List<String> get aliases => const ['update'];

  @override
  final String description =
      'Updates FlutterPilot: this CLI, the MCP server, and the packages of '
      'the app in this folder.';

  @override
  Future<void> run() async {
    final project = p.normalize(
      p.absolute(argResults!['project-root'] as String),
    );
    final install = await _install();
    if (!(argResults!['installed'] as bool)) {
      stdout.writeln('FlutterPilot ${install.label}');
      final newer = install.origin == CliOrigin.checkout
          ? Newer.none
          : await _newer(install);
      if (!newer.known) {
        stderr.writeln(
          '❌ Could not ask ${install.origin == CliOrigin.git ? install.url : 'pub.dev'} '
          'for a newer version (offline?). Nothing was changed.',
        );
        exitCode = 1;
        return;
      }
      if (install.origin == CliOrigin.checkout) {
        stdout.writeln('ℹ️ Runs from a checkout: "git pull" there updates it.');
      } else {
        stdout.writeln(
          newer.name == null
              ? '✅ This is the newest version.'
              : '⬆️ ${newer.name} is available.',
        );
      }
      if (argResults!['check'] as bool) {
        if (newer.name != null) stdout.writeln('Get it with: fp upgrade');
        return;
      }
      if (newer.name != null) {
        final code = await _dart(install.activateArgs);
        if (code != 0) {
          stderr.writeln('❌ The update failed; nothing else was changed.');
          exitCode = code;
          return;
        }
        // The rest is the new version's to do: it knows its own server and
        // package versions.
        exitCode = await _dart([
          'pub',
          'global',
          'run',
          'flutterpilot_cli:fp',
          'upgrade',
          '--installed',
          '-p',
          project,
        ]);
        return;
      }
    }

    final serverBefore = McpInstallCommand.builtServer()?.id;
    final ServerLaunch launch;
    try {
      launch = await _server(install);
    } on ProcessException catch (e) {
      stderr.writeln('❌ ${e.message}');
      exitCode = 1;
      return;
    }
    if (!File(p.join(project, 'pubspec.yaml')).existsSync()) {
      stdout.writeln(
        'ℹ️ No app in this folder: run "fp upgrade" in each app to update its '
        'packages.',
      );
      return;
    }
    var replaced = false;
    for (final client in McpClient.values) {
      final line = McpInstallCommand.updateLaunch(project, client, launch);
      if (line == null) continue;
      replaced = true;
      stdout.writeln(line);
    }
    final app = await _upgradeApp(project, install);
    if (app == null) {
      exitCode = 1;
      return;
    }
    if (!app && serverBefore == install.id && !replaced) {
      stdout.writeln('\nEverything is current.');
      return;
    }
    stdout.writeln(
      '\nDone. Restart your AI client so it starts the current server, and '
      'relaunch the app (a hot restart does not load new packages).',
    );
  }

  /// Moves the app's FlutterPilot packages to the newest: whether any moved,
  /// null if it failed (then the app is as it was).
  Future<bool?> _upgradeApp(String project, CliInstall install) async {
    final pubspec = File(p.join(project, 'pubspec.yaml'));
    final lock = File(p.join(project, 'pubspec.lock'));
    final before = pubspec.readAsStringSync();
    final lockBefore = lock.existsSync() ? lock.readAsStringSync() : null;
    final names = {
      'fp_sdk',
      for (final (plugin, _) in appPlugins.values) plugin,
    };
    final yaml = loadYaml(before);
    final editor = YamlEditor(before);
    final packages = <String>{};
    final pinned = <String>{};
    var movedToGit = false;
    final commit = install.origin == CliOrigin.checkout
        ? await _checkoutCommit(lockBefore)
        : install.commit;
    for (final section in [
      'dependencies',
      'dev_dependencies',
      'dependency_overrides',
    ]) {
      final entries = yaml is Map ? yaml[section] : null;
      if (entries is! Map) continue;
      for (final MapEntry(key: name, value: from) in entries.entries) {
        if (!names.contains(name)) continue;
        if (from is String) {
          packages.add('$name');
          // With a CLI from git, pub.dev's packages can be older than it is.
          final git = install.origin == CliOrigin.git;
          editor.update(
            [section, name],
            git
                ? gitDependency('$name', install.url, install.ref ?? 'main')
                : '^$flutterpilotVersion',
          );
          movedToGit |= git;
        } else if (from is Map && from['git'] != null) {
          packages.add('$name');
          final ref = from['git'] is Map ? '${from['git']['ref']}' : '';
          if (!RegExp(r'^[0-9a-f]{7,40}$').hasMatch(ref)) continue;
          // One commit: pub would stay on it forever.
          if (commit != null) {
            editor.update([section, name, 'git', 'ref'], commit);
          } else {
            pinned.add('$name');
          }
        }
      }
    }
    if (packages.isEmpty) {
      stdout.writeln(
        yaml is Map &&
                yaml['dependencies'] is Map &&
                (yaml['dependencies'] as Map).containsKey('fp_sdk')
            ? '✅ The app uses a FlutterPilot checkout: nothing to update.'
            : 'ℹ️ This app has no FlutterPilot packages: "fp setup" adds them.',
      );
      return false;
    }
    if (pinned.isNotEmpty) {
      stdout.writeln(
        '⚠️ ${pinned.join(', ')}: fixed to one git commit in pubspec.yaml, '
        'left there. Change its ref to update.',
      );
    }
    if (pinned.length == packages.length) return false;
    if (movedToGit) {
      stdout.writeln('📦 Taking them from git, where this CLI came from.');
      // The plugins ask for pub.dev's fp_sdk: this makes it one for all.
      final sdk = gitDependency('fp_sdk', install.url, install.ref ?? 'main');
      if (yaml['dependency_overrides'] is Map) {
        editor.update(['dependency_overrides', 'fp_sdk'], sdk);
      } else {
        editor.update(['dependency_overrides'], {'fp_sdk': sdk});
      }
    }
    final was = lockedPackages(lockBefore ?? '');
    if ('$editor' != before) pubspec.writeAsStringSync('$editor');
    stdout.writeln("⏳ Updating the app's packages…");
    final result = await _flutter(project, ['pub', 'upgrade', ...packages]);
    if (!result.ok) {
      pubspec.writeAsStringSync(before);
      if (lockBefore != null) lock.writeAsStringSync(lockBefore);
      stderr.writeln(
        "❌ The app's packages could not be updated and are as they were. "
        'flutter pub upgrade said:\n\n${result.output}',
      );
      return null;
    }
    final now = lockedPackages(
      lock.existsSync() ? lock.readAsStringSync() : '',
    );
    final moved = [
      for (final name in packages)
        if (now[name] != null && now[name] != was[name])
          '   $name ${was[name] ?? 'none'} → ${now[name]}',
    ];
    stdout.writeln(
      moved.isEmpty
          ? "✅ The app's packages are the newest."
          : "✅ Updated the app's packages:\n${moved.join('\n')}",
    );
    return moved.isNotEmpty;
  }

  /// The commit of this checkout, when the app can take it: a remote has it,
  /// and it is ahead of what the app is at now.
  Future<String?> _checkoutCommit(String? lock) async {
    final at = lockedCommit(lock ?? '', 'fp_sdk');
    final server = await McpInstallCommand.serverPackage(null);
    final checkout = _checkout ?? (server == null ? null : Checkout(server));
    if (at == null || checkout == null) return null;
    final head = await checkout.head();
    if (head == null || (await checkout.changesSince(at) ?? 0) == 0) {
      return null;
    }
    if (!head.pushed) {
      stdout.writeln(
        'ℹ️ This checkout is ahead of the app, but its commit '
        '${head.commit.substring(0, 7)} is not pushed, so pub cannot take it. '
        'Push it and run this again.',
      );
      return null;
    }
    return head.commit;
  }

  /// The git commit a `pubspec.lock` has [package] at; null for one from
  /// elsewhere.
  static String? lockedCommit(String lock, String package) {
    final yaml = loadYaml(lock);
    return switch (yaml) {
      {'packages': final Map packages} => switch (packages[package]) {
        {
          'source': 'git',
          'description': {'resolved-ref': final String commit},
        } =>
          commit,
        _ => null,
      },
      _ => null,
    };
  }

  /// What each package in a `pubspec.lock` is at: a version, or a version
  /// and the start of its git commit.
  static Map<String, String> lockedPackages(String lock) {
    final yaml = loadYaml(lock);
    final packages = yaml is Map ? yaml['packages'] : null;
    if (packages is! Map) return const {};
    return {
      for (final MapEntry(:key, :value) in packages.entries)
        '$key': switch (value) {
          {
            'source': 'git',
            'version': final version,
            'description': {'resolved-ref': final String commit},
          } =>
            '$version (git ${commit.substring(0, 7)})',
          {'version': final version} => '$version',
          _ => '',
        },
    };
  }
}
