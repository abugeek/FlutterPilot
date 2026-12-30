/// Where this CLI was installed from, so that the server and the app's
/// packages come from the same place and `fp upgrade` knows what to update.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

import 'start_command.dart';
import 'version.dart';

const flutterpilotRepo = 'https://github.com/abugeek/FlutterPilot.git';

enum CliOrigin {
  /// `dart pub global activate flutterpilot_cli`
  hosted,

  /// `dart pub global activate --source git …`
  git,

  /// Run from (or activated by path from) a FlutterPilot checkout.
  checkout,
}

class CliInstall {
  const CliInstall.hosted(this.version)
    : origin = CliOrigin.hosted,
      url = flutterpilotRepo,
      ref = null,
      commit = null;
  const CliInstall.git({
    required this.url,
    required String this.commit,
    this.ref,
  }) : origin = CliOrigin.git,
       version = flutterpilotVersion;
  const CliInstall.checkout()
    : origin = CliOrigin.checkout,
      version = flutterpilotVersion,
      url = flutterpilotRepo,
      ref = null,
      commit = null;

  final CliOrigin origin;
  final String version;

  /// The git repository: the one this CLI came from (a fork stays a fork).
  final String url;

  /// The branch or tag asked for at install; null for the default branch.
  final String? ref;
  final String? commit;

  /// Names exactly this build: a server compiled for another one is stale.
  String get id => switch (origin) {
    CliOrigin.hosted => 'hosted:$version',
    CliOrigin.git => 'git:$commit',
    CliOrigin.checkout => 'checkout',
  };

  String get label => switch (origin) {
    CliOrigin.hosted => version,
    CliOrigin.git => '$version (git ${commit!.substring(0, 7)})',
    CliOrigin.checkout => '$version (source checkout)',
  };

  /// The arguments of `dart` that install the newest version of this CLI.
  List<String> get activateArgs => [
    'pub',
    'global',
    'activate',
    if (origin == CliOrigin.git) ...[
      '--source',
      'git',
      url,
      '--git-path',
      'packages/fp_cli',
      if (ref != null) ...['--git-ref', ref!],
    ] else
      'flutterpilot_cli',
  ];

  static Future<CliInstall> detect() async {
    // An activated CLI runs from a snapshot beside the lockfile that says
    // where it came from; package URIs do not always resolve there.
    try {
      final script = Platform.script.toFilePath();
      for (final dir in [
        p.dirname(p.dirname(script)),
        // `dart pub global run` can start it from the cache's own folder.
        p.join(
          p.dirname(p.dirname(script)),
          'global_packages',
          'flutterpilot_cli',
        ),
      ]) {
        final lock = File(p.join(dir, 'pubspec.lock'));
        if (p.basename(dir) != 'flutterpilot_cli' || !lock.existsSync())
          continue;
        if (fromLock(lock.readAsStringSync()) case final found?) return found;
      }
    } catch (_) {}
    final lib = await Isolate.resolvePackageUri(
      Uri.parse('package:flutterpilot_cli/flutterpilot_cli.dart'),
    );
    return lib == null || !lib.isScheme('file')
        ? const CliInstall.checkout()
        : fromPath(lib.toFilePath());
  }

  /// From the `pubspec.lock` pub writes for a globally activated package;
  /// null when `flutterpilot_cli` is not in it (a path activation of a checkout).
  static CliInstall? fromLock(String lock) {
    final yaml = loadYaml(lock);
    final packages = yaml is Map ? yaml['packages'] : null;
    final entry = packages is Map ? packages['flutterpilot_cli'] : null;
    if (entry is! Map) return null;
    final about = entry['description'];
    return switch (entry['source']) {
      'hosted' => CliInstall.hosted('${entry['version']}'),
      'git' when about is Map && about['resolved-ref'] is String =>
        CliInstall.git(
          url: '${about['url']}',
          commit: about['resolved-ref'] as String,
          ref: about['ref'] == 'HEAD' ? null : about['ref'] as String?,
        ),
      _ => const CliInstall.checkout(),
    };
  }

  /// From where the CLI's own library is.
  static CliInstall fromPath(String lib) {
    final path = lib.replaceAll(r'\', '/');
    final hosted = RegExp(
      r'/hosted/[^/]+/flutterpilot_cli-([^/]+)/',
    ).firstMatch(path);
    if (hosted != null) return CliInstall.hosted(hosted[1]!);
    final git = RegExp(
      r'/git/[^/]+-([0-9a-f]{40})/packages/fp_cli/',
    ).firstMatch(path);
    return git == null
        ? const CliInstall.checkout()
        : CliInstall.git(url: flutterpilotRepo, commit: git[1]!);
  }

  /// What a newer FlutterPilot is called, null when this is the newest, and
  /// [Newer.unknown] when that can't be told (offline, a checkout).
  Future<Newer> newer({Duration timeout = const Duration(seconds: 4)}) async {
    switch (origin) {
      case CliOrigin.checkout:
        return Newer.unknown;
      case CliOrigin.hosted:
        final latest = await latestOnPubDev(
          'flutterpilot_cli',
          timeout: timeout,
        );
        if (latest == null) return Newer.unknown;
        return latest > Version.parse(version) ? Newer('$latest') : Newer.none;
      case CliOrigin.git:
        // Installed at one commit: there is no newer one of it.
        if (ref != null && commit!.startsWith(ref!)) return Newer.none;
        final head = await _remoteCommit(url, ref ?? 'HEAD', timeout);
        if (head == null) return Newer.unknown;
        return head == commit ? Newer.none : Newer(head.substring(0, 7));
    }
  }
}

class Newer {
  const Newer(this.name) : known = true;
  const Newer._(this.name, this.known);
  static const none = Newer._(null, true);
  static const unknown = Newer._(null, false);

  /// The newer version or commit; null when there is none, or none [known].
  final String? name;
  final bool known;
}

Future<String?> _remoteCommit(String url, String ref, Duration timeout) async {
  try {
    final process = await Process.start(
      'git',
      ['ls-remote', url, ref, '$ref^{}'],
      // Never stop at a password prompt.
      environment: const {'GIT_TERMINAL_PROMPT': '0'},
    );
    process.stderr.drain<void>().ignore();
    final out = process.stdout.transform(utf8.decoder).join();
    final code = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    if (code != 0) return null;
    return commitOf(ref, await out);
  } catch (_) {
    return null;
  }
}

/// The commit of [ref] in the output of `git ls-remote`, which matches names
/// by their end: `main` also lists `feature/main`, and `HEAD` a clone's
/// `refs/remotes/origin/HEAD`.
String? commitOf(String ref, String lsRemote) {
  final refs = {
    for (final line in const LineSplitter().convert(lsRemote))
      if (line.split('\t') case [final commit, final name]) name: commit,
  };
  // A tag wins over a branch, as in git; an annotated tag is an object of its
  // own, whose commit is under ^{}.
  return ref == 'HEAD'
      ? refs['HEAD']
      : refs['refs/tags/$ref^{}'] ??
            refs['refs/tags/$ref'] ??
            refs['refs/heads/$ref'];
}

/// The versions of [package] on pub.dev; empty when it isn't published, null
/// when pub.dev can't be asked.
Future<List<Version>?> versionsOnPubDev(
  String package, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    return await () async {
      final request = await client.getUrl(
        Uri.parse('https://pub.dev/api/packages/$package'),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 404) return <Version>[];
      if (response.statusCode != 200) return null;
      return [
        for (final v in (jsonDecode(body) as Map)['versions'] as List)
          if ((v as Map)['retracted'] != true) Version.parse('${v['version']}'),
      ];
    }().timeout(timeout);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<Version?> latestOnPubDev(
  String package, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final versions = await versionsOnPubDev(package, timeout: timeout);
  return versions == null || versions.isEmpty
      ? null
      : Version.primary(versions);
}

/// Those of [packages] that pub.dev has no version of for this release.
/// Null when pub.dev can't be asked.
Future<Set<String>?> missingOnPubDev(Iterable<String> packages) async {
  final wanted = VersionConstraint.parse('^$flutterpilotVersion');
  final names = packages.toList();
  final found = await Future.wait(names.map(versionsOnPubDev));
  if (found.contains(null)) return null;
  return {
    for (final (i, versions) in found.indexed)
      if (!versions!.any(wanted.allows)) names[i],
  };
}

/// The `flutter` of the app at [project]: the one FVM pinned for it, else the
/// one on the PATH.
String flutterFor(String project) {
  final name = Platform.isWindows ? 'flutter.bat' : 'flutter';
  final pinned = File(p.join(project, '.fvm', 'flutter_sdk', 'bin', name));
  return pinned.existsSync() ? pinned.path : 'flutter';
}

/// The folder of [package] in the FlutterPilot repository.
String packageFolder(String package) =>
    package == 'fp_sdk' ? 'packages/$package' : 'packages/plugins/$package';

/// What a pubspec gets for [package] from git.
Map<String, Object> gitDependency(String package, String url, String ref) => {
  'git': {'url': url, 'path': packageFolder(package), 'ref': ref},
};

/// Runs `flutter [args]` in [project]: whether it worked, and what it said.
typedef FlutterRunner =
    Future<({bool ok, String output})> Function(
      String project,
      List<String> args,
    );

Future<({bool ok, String output})> runFlutter(
  String project,
  List<String> args,
) async {
  try {
    final result = await runProgram([
      flutterFor(project),
      ...args,
    ], workingDirectory: project);
    return (
      ok: result.exitCode == 0,
      output: '${result.stdout}${result.stderr}'.trim(),
    );
  } on ProcessException catch (e) {
    return (ok: false, output: 'Could not run flutter: ${e.message}');
  }
}
