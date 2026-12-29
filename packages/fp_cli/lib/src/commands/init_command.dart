import 'dart:convert';
import 'dart:io';
import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import '../dart_sdk.dart';
import '../app_wiring.dart';
import '../install_source.dart';
import '../start_command.dart';
import '../version.dart';

/// App dependency -> (FlutterPilot plugin, wiring line the user must add).
/// Shared by `init` (adds the plugin) and `doctor` (checks it is wired).
const appPlugins = {
  'flutter_riverpod': (
    'fp_riverpod',
    'ProviderScope(observers: [RiverpodPilotObserver()], child: ...)',
  ),
  'riverpod': (
    'fp_riverpod',
    'ProviderScope(observers: [RiverpodPilotObserver()], child: ...)',
  ),
  'flutter_bloc': ('fp_bloc', 'Bloc.observer = BlocPilotObserver();'),
  'bloc': ('fp_bloc', 'Bloc.observer = BlocPilotObserver();'),
  'dio': (
    'fp_dio',
    'DioPilotInterceptor.register();  // in main(), so its tools are listed '
        'before the first request; and dio.interceptors.add('
        'DioPilotInterceptor()) on every Dio you create',
  ),
  'drift': ('fp_drift', "DriftPilotInspector.registerDatabase('main', db);"),
  'hive': ('fp_hive', 'HivePilotInspector.registerBox(box);'),
  'hive_flutter': ('fp_hive', 'HivePilotInspector.registerBox(box);'),
  'hive_ce': ('fp_hive', 'HivePilotInspector.registerBox(box);'),
  'hive_ce_flutter': ('fp_hive', 'HivePilotInspector.registerBox(box);'),
  'shared_preferences': (
    'fp_shared_preferences',
    'SharedPrefsPilotInspector.register(await SharedPreferences.getInstance());',
  ),
  'go_router': ('fp_gorouter', 'GoRouterPilotInspector.register(router);'),
  'supabase_flutter': (
    'fp_supabase',
    'SupabasePilotInspector.register(Supabase.instance.client);',
  ),
  // Not firebase_core: the plugin brings Auth + Firestore, which an app
  // using only e.g. Analytics shouldn't get.
  'firebase_auth': (
    'fp_firebase',
    'FirebasePilotInspector.register(auth: FirebaseAuth.instance, '
        'firestore: FirebaseFirestore.instance);',
  ),
  'cloud_firestore': (
    'fp_firebase',
    'FirebasePilotInspector.register(auth: FirebaseAuth.instance, '
        'firestore: FirebaseFirestore.instance);',
  ),
  'flutter_secure_storage': (
    'fp_secure_storage',
    'SecureStoragePilotInspector.register(storage);',
  ),
  'connectivity_plus': (
    'fp_connectivity',
    'ConnectivityPilotInspector.register();',
  ),
  'sqflite': (
    'fp_sqflite',
    "SqflitePilotInspector.registerDatabase('main', db);",
  ),
};

/// Direct hosted dependencies shared with the plugin manifests. The CLI can
/// run without a checkout, so a test keeps these ranges in sync with them.
const pluginConstraints = {
  'flutter_bloc': '>=8.1.5 <10.0.0',
  'riverpod': '>=3.0.0 <4.0.0',
  'dio': '^5.4.3',
  'drift': '>=2.0.0 <3.0.0',
  'shared_preferences': '^2.2.0',
  'go_router': '>=14.8.0 <19.0.0',
  'supabase_flutter': '>=2.14.0 <3.0.0',
  'firebase_auth': '>=5.0.0 <8.0.0',
  'cloud_firestore': '>=5.0.0 <8.0.0',
  'flutter_secure_storage': '>=9.0.0 <12.0.0',
  'connectivity_plus': '>=6.0.0 <8.0.0',
  'sqflite': '>=2.0.0 <3.0.0',
};

/// Only rule out a plugin if we can prove a direct conflict. Leave overrides,
/// custom sources and transitive dependencies to pub. Key by plugin so a
/// second trigger (e.g. cloud_firestore) cannot re-add a conflicting plugin.
Map<String, String> pluginConflicts(Map pubspec) {
  final overrides = pubspec['dependency_overrides'];
  final conflicts = <String, String>{};
  for (final section in ['dependencies', 'dev_dependencies']) {
    final deps = pubspec[section];
    if (deps is! Map) continue;
    for (final MapEntry(key: name, value: required)
        in pluginConstraints.entries) {
      final plugin = appPlugins[name]!.$1;
      if (overrides is Map &&
          (overrides.containsKey(name) || overrides.containsKey(plugin))) {
        continue;
      }
      final dep = deps[name];
      final range = dep is Map && dep.containsKey('hosted')
          ? dep['version']
          : dep;
      if (range is! String) continue;
      try {
        final supported = VersionConstraint.parse(required);
        if (!supported.allowsAny(VersionConstraint.parse(range))) {
          conflicts[plugin] =
              '$plugin requires $name $required, app declares $range';
        }
      } on FormatException {
        // Retain pub's own diagnostic for invalid/unknown constraint syntax.
      }
    }
  }
  return conflicts;
}

/// Whether an edit of the app's main file brought compile errors.
typedef MainCheck =
    Future<bool> Function(
      String project,
      File main,
      String original,
      String edited,
    );

/// `register()` lists the Dio tools; only requests through a hooked `Dio` show
/// up in them, and which ones to hook is the app's to say.
const dioHook =
    'dio.interceptors.add(DioPilotInterceptor());  // on every Dio you '
    'create, or its requests are not seen';

/// Whether [sources] register the Dio plugin but hook it into no `Dio`.
bool dioUnhooked(String sources) =>
    sources.contains('DioPilotInterceptor') &&
    !RegExp(r'DioPilotInterceptor\s*\(').hasMatch(sources);

// Registering a new legacy instance can show an empty cache even after a
// successful async write. Keep the plugin available for mixed-API apps.
bool asyncPrefsOnly(String sources) =>
    RegExp(r'\bSharedPreferencesAsync\s*\(').hasMatch(sources) &&
    !RegExp(r'\bSharedPreferences\s*\.\s*getInstance\b').hasMatch(sources);

const asyncPrefsNote =
    'fp_shared_preferences reads only the legacy SharedPreferences cache, '
    'so verify SharedPreferencesAsync through the app UI.';

/// The class a plugin's wiring line uses (`DioPilotInterceptor`): once it
/// appears in the app's code, the plugin is wired.
String? wiringSymbol(String wiring) =>
    RegExp(r'\b[A-Z]\w*Pilot\w*\b').firstMatch(wiring)?[0];

/// All of the app's own Dart code, concatenated: `lib/`, and `tool/` and
/// `bin/`, where an app keeps a dev-only entrypoint that wires FlutterPilot
/// (`flutter run -t tool/pilot_main.dart`) so that `lib/` never imports it.
String appSources(String project) {
  final buffer = StringBuffer();
  for (final name in const ['lib', 'tool', 'bin']) {
    final dir = Directory(p.join(project, name));
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync(recursive: true)) {
      if (f is File && f.path.endsWith('.dart')) {
        try {
          buffer.writeln(f.readAsStringSync());
        } catch (_) {}
      }
    }
  }
  return buffer.toString();
}

/// Command to initialize FlutterPilot in an existing Flutter project.
class InitCommand extends Command<void> {
  @override
  final String name = 'init';

  @override
  final String description =
      'Adds the FlutterPilot SDK and the plugins for the packages this Flutter '
      'app uses, and wires what it can. "setup" does this and connects your '
      'AI client.';

  /// [guided]: run by `setup`, which says what comes next itself.
  InitCommand({
    this.guided = false,
    FlutterRunner? flutter,
    Future<CliInstall> Function()? install,
    Future<Set<String>?> Function(Iterable<String>)? missing,
    MainCheck? breaks,
  }) : _flutter = flutter ?? runFlutter,
       _install = install ?? CliInstall.detect,
       _missing = missing ?? missingOnPubDev,
       _breaks = breaks ?? _breaksMain {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        help: 'Path to Flutter project root (where pubspec.yaml lives).',
        defaultsTo: '.',
      )
      ..addOption(
        'local',
        help:
            'Path to a local FlutterPilot checkout. Uses path dependencies '
            'instead of git (for testing unpushed changes).',
      )
      ..addOption(
        'ref',
        help: 'Git ref (branch, tag, or commit) to pin when using git.',
        defaultsTo: 'main',
      )
      ..addOption(
        'source',
        allowed: ['auto', 'hosted', 'git'],
        defaultsTo: 'auto',
        help:
            'Where the packages come from. auto: what the app uses already, '
            'else pub.dev (^$flutterpilotVersion), or git when this CLI came '
            'from git or pub.dev lacks a package. --ref implies git, --local '
            'a path.',
      )
      ..addFlag(
        'pub',
        defaultsTo: true,
        help:
            'Run "flutter pub get". A plugin that cannot be resolved is left '
            'out; if the SDK itself cannot, nothing is changed.',
      );
  }

  final bool guided;
  final FlutterRunner _flutter;
  final Future<CliInstall> Function() _install;
  final Future<Set<String>?> Function(Iterable<String>) _missing;
  final MainCheck _breaks;

  @override
  Future<void> run() async {
    final rootPath = argResults?['project-root'] as String? ?? '.';
    final local = argResults?['local'] as String?;
    final ref = argResults?['ref'] as String? ?? 'main';

    final pubspecFile = File(p.join(rootPath, 'pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      throw UsageException(
        'No pubspec.yaml found in ${p.absolute(rootPath)}. Are you in a Flutter project?',
        usage,
      );
    }
    if (local != null &&
        !File(
          p.join(local, 'packages', 'fp_sdk', 'pubspec.yaml'),
        ).existsSync()) {
      throw UsageException(
        '--local "$local" is not a FlutterPilot checkout.',
        usage,
      );
    }

    final pubspecContent = await pubspecFile.readAsString();
    final yaml = loadYaml(pubspecContent) as YamlMap;
    final dependencies = (yaml['dependencies'] as Map?) ?? const {};
    if (yaml['workspace'] is List && !dependencies.containsKey('flutter')) {
      stderr.writeln(
        'This workspace root has no Flutter dependency, so run fp init in the app folder.',
      );
      exitCode = 1;
      return;
    }

    final detected = <String, (String, String)>{
      for (final e in appPlugins.entries)
        if (dependencies.containsKey(e.key)) e.value.$1: e.value,
    };
    late final originalSources = appSources(rootPath);
    if (detected.containsKey('fp_shared_preferences') &&
        asyncPrefsOnly(originalSources)) {
      detected.remove('fp_shared_preferences');
      stdout.writeln('⚠️ $asyncPrefsNote');
    }

    for (final entry in pluginConflicts(yaml).entries) {
      if (detected.remove(entry.key) == null) continue;
      final installed = dependencies.containsKey(entry.key);
      stdout.writeln(
        '${installed ? "Left existing dependency unchanged" : "Skipped optional plugin"}: '
        '${entry.value}.',
      );
    }

    final from = await _source(
      rootPath,
      local: local,
      ref: argResults?.wasParsed('ref') ?? false ? ref : null,
      asked: argResults?['source'] as String? ?? 'auto',
      current: dependencies['fp_sdk'],
      packages: ['fp_sdk', ...detected.keys],
    );
    var sharedOverride = false;
    if (yaml['resolution'] == 'workspace' && !from.hosted) {
      final shared = await _workspaceOverride(rootPath, from.entry('fp_sdk'));
      if (shared == null) {
        stderr.writeln(
          'Cannot verify a matching workspace fp_sdk override, so check '
          'dart pub workspace list and keep one override for the requested source.',
        );
        exitCode = 1;
        return;
      }
      sharedOverride = shared;
    }
    stdout.writeln('📦 ${from.say}');
    stdout.writeln(
      '📦 Detected: ${detected.isEmpty ? "no supported packages" : detected.keys.join(", ")}',
    );

    // Resolve before touching any code: an app that no longer gets its
    // packages is a worse first impression than one without a plugin.
    String wanted() => _withPackages(
      pubspecContent,
      yaml,
      ['fp_sdk', ...detected.keys],
      from,
      sharedOverride: sharedOverride,
    );
    if (wanted() == pubspecContent) {
      stdout.writeln('ℹ️ pubspec.yaml already has FlutterPilot.');
    } else {
      await pubspecFile.writeAsString(wanted());
      stdout.writeln('✅ Updated pubspec.yaml.');
    }
    final pub = argResults?['pub'] as bool? ?? true;
    if (pub) {
      stdout.writeln('⏳ flutter pub get…');
      while (true) {
        final got = await _flutter(rootPath, const ['pub', 'get']);
        if (got.ok) break;
        // Offline: no choice of plugins helps.
        final offline = RegExp(
          'socket error|Failed host lookup|SocketException|Git error',
          caseSensitive: false,
        ).hasMatch(got.output);
        // Only what this run added: what the app had is not init's to drop.
        final added = [
          for (final plugin in detected.keys)
            if (!dependencies.containsKey(plugin)) plugin,
        ];
        if (offline ||
            added.isEmpty ||
            got.output.startsWith('Could not run')) {
          await pubspecFile.writeAsString(pubspecContent);
          stderr.writeln(
            '❌ flutter pub get failed, so pubspec.yaml is back as it was and '
            'nothing else was changed. It said:\n\n'
            '${_lastLines(got.output, 15)}\n\n'
            '${offline ? 'Check the connection and run this again.' : 'Fix that and run this again.'}',
          );
          exitCode = 1;
          return;
        }
        final blamed = [
          for (final plugin in added)
            if (RegExp('\\b$plugin\\b').hasMatch(got.output)) plugin,
        ];
        final dropped = blamed.isEmpty ? added : blamed;
        dropped.forEach(detected.remove);
        stdout.writeln(
          '⚠️ Left out ${dropped.join(', ')}: this app cannot resolve '
          '${dropped.length == 1 ? 'it' : 'them'}. The rest works without. '
          'pub said:\n   ${_lastLines(got.output, 4).replaceAll('\n', '\n   ')}',
        );
        await pubspecFile.writeAsString(wanted());
      }
      stdout.writeln('✅ Packages resolved.');
    }

    final mainFile = File(p.join(rootPath, 'lib', 'main.dart'));
    final original = mainFile.existsSync() ? mainFile.readAsStringSync() : '';
    final trackedBefore = original.contains('NavigationTracker');
    var main = original;
    var wired = const <String>[];
    final done = <String>[];
    if (mainFile.existsSync()) {
      final initialized = withInitialize(original);
      if (initialized == null) {
        stdout.writeln(
          '⚠️ Could not find main() in lib/main.dart. Add `FlutterPilot.initialize();` at its start manually.',
        );
      } else if (initialized == original) {
        stdout.writeln(
          'ℹ️ lib/main.dart already calls FlutterPilot.initialize().',
        );
      } else {
        done.add('✅ Added FlutterPilot.initialize() to lib/main.dart.');
      }
      main = initialized ?? original;
      final tracked = withNavigationTracker(main);
      if (tracked != main) {
        main = tracked;
        done.add('✅ Added NavigationTracker() to the navigatorObservers.');
      }
      if (initialized != null) {
        final result = wirePlugins(
          main,
          plugins: detected.keys.toSet(),
          sources: originalSources,
          blocPackage: dependencies.containsKey('flutter_bloc')
              ? 'flutter_bloc'
              : 'bloc',
        );
        main = result.main;
        wired = result.wired;
        if (wired.isNotEmpty) {
          done.add('✅ Wired ${wired.join(', ')} in lib/main.dart.');
        }
      }
      if (main != original) {
        main = withImports(main, const ['package:fp_sdk/fp_sdk.dart']);
        await mainFile.writeAsString(main);
        if (pub && await _breaks(rootPath, mainFile, original, main)) {
          await mainFile.writeAsString(original);
          stdout.writeln(
            '⚠️ The usual lines do not compile in this lib/main.dart, so it is '
            'back as it was. Add them yourself: FlutterPilot.initialize(); '
            'first in main(), with import \'package:fp_sdk/fp_sdk.dart\';',
          );
          main = original;
        } else {
          done.forEach(stdout.writeln);
        }
      }
    }

    for (final line in addMacosNetworkClient(rootPath)) {
      stdout.writeln(line);
    }

    // Only the plugins the app doesn't use yet (a re-run lists none).
    final sources = appSources(rootPath);
    final unwired = {
      for (final MapEntry(key: plugin, value: (_, line)) in detected.entries)
        if (!sources.contains(wiringSymbol(line) ?? line)) plugin: line,
      if (detected.containsKey('fp_dio') && dioUnhooked(sources))
        'fp_dio': dioHook,
    };
    if (guided) return; // setup ends with what doctor finds

    var step = 0;
    stdout.writeln('\nNext steps:');
    if (!pub) stdout.writeln('  ${++step}. flutter pub get');
    stdout.writeln(
      '  ${++step}. ${routeTrackingStep(main, trackerAdded: main.contains('NavigationTracker') && !trackedBefore, trackedBefore: trackedBefore, goRouter: detected.containsKey('fp_gorouter'))}',
    );
    if (unwired.isNotEmpty) {
      stdout.writeln(
        '  ${++step}. Wire each plugin (import package:<plugin>/<plugin>.dart) — they do nothing until you do:',
      );
      for (final MapEntry(key: plugin, value: line) in unwired.entries) {
        stdout.writeln('       $plugin:  $line');
      }
    } else if (detected.isNotEmpty) {
      stdout.writeln(
        '  ${++step}. Plugins: wired (${detected.keys.join(', ')}).',
      );
    }
    stdout.writeln(
      '  ${++step}. fp mcp install (connects Claude Code, Cursor, VS Code, '
      'Codex, Gemini CLI and more), then run the app: the server finds it.',
    );
  }

  /// Where the packages come from: [entry] is what the pubspec gets for one.
  Future<({Object Function(String package) entry, bool hosted, String say})>
  _source(
    String rootPath, {
    required String? local,
    required String? ref,
    required String asked,
    required Object? current,
    required List<String> packages,
  }) async {
    ({Object Function(String) entry, bool hosted, String say}) checkout(
      String root,
    ) => (
      entry: (package) => {
        'path': relativePosix(
          p.absolute(root, packageFolder(package)),
          from: p.absolute(rootPath),
        ),
      },
      hosted: false,
      say: 'Using the FlutterPilot checkout at $root.',
    );
    ({Object Function(String) entry, bool hosted, String say}) git(
      String url,
      String ref,
      String why,
    ) => (
      entry: (package) => gitDependency(package, url, ref),
      hosted: false,
      say: 'Using git ($ref)$why.',
    );
    final hosted = (
      entry: (String _) => '^$flutterpilotVersion' as Object,
      hosted: true,
      say: 'Using pub.dev (FlutterPilot ^$flutterpilotVersion).',
    );

    if (local != null) return checkout(local);
    if (asked == 'hosted') return hosted;
    if (asked == 'auto' && ref == null && current is Map) {
      // Set up already: a new plugin joins the SDK where that comes from.
      if (current['path'] case final String path) {
        return checkout(p.normalize(p.join(_real(rootPath), path, '..', '..')));
      }
      if (current['git'] case final Map from when from['ref'] is String) {
        return git('${from['url']}', '${from['ref']}', ', as this app does');
      }
    }
    final install = await _install();
    if (asked == 'git' || ref != null) {
      return git(install.url, ref ?? install.ref ?? 'main', '');
    }
    if (install.origin == CliOrigin.git) {
      return git(
        install.url,
        install.ref ?? 'main',
        ', where this CLI came from',
      );
    }
    final missing = await _missing(packages);
    if (missing != null && missing.isEmpty) return hosted;
    return git(
      install.url,
      'main',
      missing == null
          ? ': pub.dev did not answer (--source hosted to use it anyway)'
          : ': pub.dev has no ${missing.join(', ')} for this release',
    );
  }

  /// Pub allows just one override per workspace. Ask pub which members
  /// participate (including globs and nested workspaces), even before the
  /// first get. Never silently take a different checkout from another app.
  /// Null means the requested source could not be verified.
  static Future<bool?> _workspaceOverride(String project, Object sdk) async {
    try {
      final result = await runProgram([
        dartExecutable,
        'pub',
        'workspace',
        'list',
        '--json',
      ], workingDirectory: project);
      if (result.exitCode != 0) return null;
      final data = jsonDecode(result.stdout as String) as Map;
      for (final member in data['packages'] as List) {
        final dir = member['path'] as String;
        for (final name in ['pubspec_overrides.yaml', 'pubspec.yaml']) {
          if (name == 'pubspec.yaml' && p.equals(_real(dir), _real(project))) {
            continue;
          }
          final file = File(p.join(dir, name));
          if (!file.existsSync()) continue;
          final overrides = loadYaml(
            file.readAsStringSync(),
          )?['dependency_overrides'];
          if (overrides is! Map) continue;
          if (!overrides.containsKey('fp_sdk')) break;
          final matches = switch ((sdk, overrides['fp_sdk'])) {
            ({'path': final String wanted}, {'path': final String path}) =>
              p.equals(
                _real(p.join(_real(project), wanted)),
                _real(p.join(_real(dir), path)),
              ),
            ({'git': final Map wanted}, {'git': final Map git}) =>
              wanted.keys.every((key) => wanted[key] == git[key]),
            _ => false,
          };
          return matches ? true : null;
        }
      }
      return false;
    } on IOException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// The app's [pubspec] with [packages] coming [from] one place.
  ///
  /// Regular dependencies (not dev_dependencies): lib/main.dart imports them.
  /// FlutterPilot.initialize() is a no-op in release builds.
  static String _withPackages(
    String pubspec,
    YamlMap yaml,
    List<String> packages,
    ({Object Function(String package) entry, bool hosted, String say}) from, {
    required bool sharedOverride,
  }) {
    final editor = YamlEditor(pubspec);
    for (final package in packages) {
      editor.update(['dependencies', package], from.entry(package));
    }
    // Plugins depend on hosted fp_sdk; from git or a checkout,
    // force them onto the same source. From pub.dev they already are: drop
    // an override an earlier git init left.
    final overrides = yaml['dependency_overrides'];
    if (from.hosted) {
      if (overrides is Map && overrides.containsKey('fp_sdk')) {
        if (overrides.length == 1) {
          editor.remove(['dependency_overrides']);
        } else {
          editor.remove(['dependency_overrides', 'fp_sdk']);
        }
      }
    } else if (packages.length > 1 && !sharedOverride) {
      if (overrides == null) {
        editor.update(
          ['dependency_overrides'],
          {'fp_sdk': from.entry('fp_sdk')},
        );
      } else {
        editor.update(['dependency_overrides', 'fp_sdk'], from.entry('fp_sdk'));
      }
    }
    return editor.toString();
  }

  /// Whether [edited] has compile errors [original] did not have.
  static Future<bool> _breaksMain(
    String project,
    File main,
    String original,
    String edited,
  ) async {
    Future<int?> errors() async {
      try {
        final flutter = flutterFor(project);
        final dart = flutter == 'flutter'
            ? dartExecutable
            : p.join(
                p.dirname(flutter),
                Platform.isWindows ? 'dart.bat' : 'dart',
              );
        final result = await runProgram([
          dart,
          'analyze',
          '--format=machine',
          p.absolute(main.path),
        ], workingDirectory: project);
        return RegExp(
          r'^ERROR\|',
          multiLine: true,
        ).allMatches('${result.stdout}${result.stderr}').length;
      } on ProcessException {
        return null;
      }
    }

    final after = await errors();
    if (after == null || after == 0) return false;
    await main.writeAsString(original);
    final before = await errors();
    await main.writeAsString(edited);
    return before != null && after > before;
  }

  static String _lastLines(String text, int count) {
    final lines = [
      for (final line in text.split(RegExp(r'\r?\n')))
        if (line.trim().isNotEmpty) line.trimRight(),
    ];
    return lines
        .skip(lines.length > count ? lines.length - count : 0)
        .join('\n');
  }

  /// [to] relative to [from], with forward slashes. The path is written into
  /// pubspec.yaml, which is committed: on Windows `p.relative` gives
  /// `..\FlutterPilot\…` (or `D:\…` when the app is on another drive), and
  /// either trips the `path_not_posix` lint in an app that enables it (field
  /// test #326). A Windows file name cannot contain a backslash, so replacing
  /// the separator is enough.
  static String relativePosix(String to, {required String from}) =>
      p.relative(_real(to), from: _real(from)).replaceAll(r'\', '/');

  /// `..` climbs the real folders, so a path through a symlink (macOS's own
  /// /var is one) needs its target before counting them.
  static String _real(String path) {
    final absolute = p.normalize(p.absolute(path));
    try {
      return Directory(absolute).resolveSymbolicLinksSync();
    } on FileSystemException {
      return absolute;
    }
  }

  /// macOS apps run sandboxed: without `com.apple.security.network.client`
  /// every HTTP request fails with errno = 1. Adds it to both entitlement
  /// files when the project has a macOS runner, and turns the sandbox off in
  /// DebugProfile (see [withoutSandbox]); returns lines for the user.
  static List<String> addMacosNetworkClient(String rootPath) {
    final runner = Directory(p.join(rootPath, 'macos', 'Runner'));
    if (!runner.existsSync()) return const [];
    final out = <String>[];
    for (final name in ['DebugProfile', 'Release']) {
      final file = File(p.join(runner.path, '$name.entitlements'));
      final rel = 'macos/Runner/$name.entitlements';
      if (!file.existsSync()) {
        out.add(
          '⚠️ No $rel: add com.apple.security.network.client to your '
          'macOS entitlements so HTTP works.',
        );
        continue;
      }
      var content = file.readAsStringSync();
      if (name == 'DebugProfile') {
        final open = withoutSandbox(content);
        if (open != content) {
          file.writeAsStringSync(content = open);
          out.add(
            '✅ Turned the app sandbox off in $rel so hot reload works '
            'without App Management permission (Release stays sandboxed).',
          );
        }
      }
      final patched = withNetworkClient(content);
      if (patched == null) {
        out.add(
          '⚠️ Could not edit $rel: add <key>com.apple.security.'
          'network.client</key><true/> yourself so HTTP works.',
        );
      } else if (patched != content) {
        file.writeAsStringSync(patched);
        out.add(
          '✅ Added the network.client entitlement to $rel '
          '(macOS HTTP needs it).',
        );
      }
    }
    return out;
  }

  /// [plist] with `com.apple.security.app-sandbox` true changed to false.
  ///
  /// Hot reload on macOS copies the new kernel into the app's temp directory;
  /// for a sandboxed app that is inside `~/Library/Containers/<id>`, which
  /// macOS keeps the process that ran `flutter run` out of unless it has App
  /// Management permission. flutter_tools always writes the file directly
  /// for desktop devices, so this is the only fix needing no permission.
  static String withoutSandbox(String plist) => plist.replaceFirstMapped(
    RegExp(r'(<key>com\.apple\.security\.app-sandbox</key>\s*)<true\s*/>'),
    (m) => '${m[1]}<false/>',
  );

  /// [plist] with `com.apple.security.network.client` set to true before
  /// the top-level `</dict>`; unchanged if the key is there (even false:
  /// that's the developer's choice); null if there's no `</dict>`.
  static String? withNetworkClient(String plist) {
    const key = 'com.apple.security.network.client';
    if (plist.contains('<key>$key</key>')) return plist;
    final end = plist.lastIndexOf('</dict>');
    if (end < 0) return null;
    // Match the file's indentation (Flutter's template uses a tab).
    final indent =
        RegExp(r'\n([ \t]+)<key>').firstMatch(plist)?.group(1) ?? '\t';
    return '${plist.substring(0, end)}$indent<key>$key</key>\n'
        '$indent<true/>\n${plist.substring(end)}';
  }

  /// Next step 2: what init did about route tracking, and what's left.
  /// Without any tracking, the SDK names routes after the on-screen page.
  static String routeTrackingStep(
    String main, {
    required bool trackerAdded,
    required bool trackedBefore,
    required bool goRouter,
  }) {
    if (goRouter) {
      return 'Route tracking (go_router): wire fp_gorouter '
          '(below) for full locations like /story/42; until then routes are '
          "named after the on-screen page's path pattern.";
    }
    if (trackerAdded) {
      return 'Route tracking: added NavigationTracker() to navigatorObservers.';
    }
    if (trackedBefore) {
      return 'Route tracking: already wired (NavigationTracker).';
    }
    if (RegExp(r'App\.router\s*\(').hasMatch(main)) {
      return "Route tracking: MaterialApp.router can't take "
          "NavigationTracker; routes are named after the on-screen page's "
          "name. Your router's FlutterPilot plugin gives full locations.";
    }
    return 'Add `navigatorObservers: [NavigationTracker()]` to your '
        'MaterialApp (not found in lib/main.dart). Until then routes are '
        "named after the on-screen page's name.";
  }
}
