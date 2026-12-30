import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

String guardDigest(File f) {
  // A large kernel need not enter the guard's Dart heap. macOS ships a
  // native SHA-256. Other platforms and unavailable tools use package:crypto.
  if (Platform.isMacOS && f.lengthSync() >= 4 * 1024 * 1024) {
    try {
      final result = Process.runSync('/usr/bin/openssl', [
        'dgst',
        '-sha256',
        '-binary',
        f.absolute.path,
      ], stdoutEncoding: null);
      final bytes = result.stdout as List<int>;
      if (result.exitCode == 0 && bytes.length == 32) {
        return base64Encode(bytes);
      }
    } on ProcessException {
      // Fall through.
    }
  }
  return base64Encode(sha256.convert(f.readAsBytesSync()).bytes);
}

/// Snapshot local inputs, not the build, test results or SDK/pub cache.
/// Compare sets as well as contents: deletions and checkout with old mtimes
/// must invalidate the resident compiler too.
class GuardInputs {
  bool cacheable = true;
  final files = <String, String>{};
  final dart = <String, String>{};
  final scenarios = <String, String>{};

  final Directory root;
  final File config;
  GuardInputs(this.root, this.config) {
    void add(File f, {bool fixture = false, bool library = false}) {
      final path = p.normalize(f.absolute.path);
      final source = library && path.endsWith('.dart');
      final inputs = fixture
          ? scenarios
          : source
          ? dart
          : files;
      inputs[path] = guardDigest(f);
    }

    void scan(Directory dir, {bool library = false, bool top = true}) {
      if (!dir.existsSync()) return;
      for (final entry in dir.listSync(followLinks: false)) {
        if (entry is Directory) {
          final name = p.basename(entry.path);
          // lib/build/ and lib/test/ can contain real application code.
          if (library ||
              !const {
                '.git',
                '.dart_tool',
                '.gradle',
                '.symlinks',
                '.idea',
                'Pods',
                '.claude',
                '.codex',
                '.vscode',
                'build',
                'ephemeral',
                'node_modules',
                'flutterpilot',
                'test',
                'integration_test',
                'coverage',
              }.contains(name)) {
            // A workspace root holds its members. Their lib is Dart source,
            // not a general file whose every edit needs a full rebuild.
            final source =
                name == 'lib' &&
                (top || File(p.join(dir.path, 'pubspec.yaml')).existsSync());
            scan(entry, library: library || source, top: false);
          }
        } else if (entry is Link) {
          // An alias inside lib or assets can change without a new link.
          // Do not follow directory cycles or reuse an unverified build.
          cacheable = false;
        } else if (entry is File && p.basename(entry.path) != '.git') {
          add(entry, library: library);
        }
      }
    }

    void package(Directory dir) {
      scan(dir);
      // An asset can be in a normally ignored folder, or even be the
      // source of an unused function bundled for display by the app.
      final spec = File(p.join(dir.path, 'pubspec.yaml'));
      if (!spec.existsSync()) return;
      try {
        final flutter = loadYaml(spec.readAsStringSync())?['flutter'];
        if (flutter is! Map) return;
        final variantFolders = <String>{};
        for (final asset in [
          ...?flutter['assets'] as List?,
          ...?flutter['shaders'] as List?,
          for (final family in flutter['fonts'] as List? ?? [])
            ...family['fonts'] as List,
        ]) {
          final name = asset is Map ? asset['path'] ?? asset['asset'] : asset;
          if (name is! String) {
            cacheable = false;
            continue;
          }
          final path = p.normalize(p.join(dir.path, name));
          if (!p.isWithin(dir.path, path) || Link(path).existsSync()) {
            cacheable = false;
            continue;
          }
          void include(File file) {
            if (!files.containsKey(file.path) && file.existsSync()) add(file);
          }

          final folder = Directory(path);
          if (folder.existsSync()) {
            for (final entry in folder.listSync(
              recursive: true,
              followLinks: false,
            )) {
              if (entry is Link) cacheable = false;
              if (entry is File) include(entry);
            }
          } else {
            final file = File(path);
            include(file);
            // Flutter bundles resolution variants even for a single entry
            // (including when there is no base file). Match the hook scan.
            if (variantFolders.add(file.parent.path) &&
                file.parent.existsSync()) {
              for (final entry in file.parent.listSync(followLinks: false)) {
                if (!RegExp(
                  r'\d+(\.\d*)?x$',
                ).hasMatch(p.basename(entry.path))) {
                  continue;
                }
                if (entry is Link) cacheable = false;
                if (entry is Directory) scan(entry);
              }
            }
          }
        }
      } catch (_) {
        cacheable = false;
      }
    }

    add(config);
    for (final name in [
      '.dart_tool/package_graph.json',
      '.flutter-plugins-dependencies',
    ]) {
      final f = File(p.join(root.path, name));
      if (f.existsSync()) add(f);
    }
    final resolution = jsonDecode(config.readAsStringSync()) as Map;
    final external = [
      for (final name in ['pubCache', 'flutterRoot'])
        if (resolution[name] case final String uri)
          Directory.fromUri(Uri.parse(uri)).path,
    ];
    for (final dependency in resolution['packages'] as List) {
      final uri = dependency['rootUri'] as String;
      final dir = Directory.fromUri(config.uri.resolve(uri));
      if (p.equals(dir.path, root.absolute.path) ||
          external.any((base) => p.isWithin(base, dir.path)) ||
          (external.isEmpty && !uri.startsWith('../'))) {
        continue;
      }
      package(dir);
    }
    package(root);
    final launch = File(p.join(root.path, 'flutterpilot', 'launch.json'));
    if (launch.existsSync()) {
      add(launch);
      // A target such as test/dev.dart can import siblings and parts.
      // Cover both -t path and --target=path outside the usual lib scan.
      try {
        if (jsonDecode(launch.readAsStringSync()) case {
          'command': final List args,
        }) {
          for (final arg in args.whereType<String>()) {
            if (!arg.endsWith('.dart')) continue;
            final path = p.normalize(
              p.join(root.path, arg.replaceFirst(RegExp(r'^--target='), '')),
            );
            if (!p.isWithin(root.path, path)) {
              cacheable = false;
              continue;
            }
            final parts = p.split(p.relative(path, from: root.path));
            if (parts.first == 'lib') continue;
            if (parts.length == 1) {
              if (File(path).existsSync()) add(File(path));
            } else {
              final dir = Directory(p.join(root.path, parts.first));
              if (!dir.existsSync()) continue;
              for (final entry in dir.listSync(
                recursive: true,
                followLinks: false,
              )) {
                if (entry is Link) cacheable = false;
                if (entry is File && entry.path.endsWith('.dart')) add(entry);
              }
            }
          }
        }
      } on FormatException {
        // The launch itself reports a malformed command.
      }
    }
    for (final name in ['scenarios', 'flows']) {
      final dir = Directory(p.join(root.path, 'flutterpilot', name));
      if (dir.existsSync()) {
        for (final file in dir.listSync(followLinks: false)) {
          if (!file.path.endsWith('.json')) continue;
          if (file is Link) cacheable = false;
          if (file is File) add(file, fixture: true);
        }
      }
    }
  }

  bool fixturesChanged(GuardInputs old) =>
      scenarios.length != old.scenarios.length ||
      scenarios.keys.any((k) => scenarios[k] != old.scenarios[k]);

  bool rebuild(GuardInputs old) =>
      files.length != old.files.length ||
      files.keys.any((k) => files[k] != old.files[k]);

  List<String> changed(GuardInputs old) => since(old.dart);

  List<String> since(Map<String, String> previous) => [
    for (final k in {...dart.keys, ...previous.keys})
      if (dart[k] != previous[k]) k,
  ];
}

/// One manifest beside Flutter's output, protected by the same build lock.
/// No extra copy of the bundle survives a check. Recompute the dependency
/// list from Flutter's stamps, never take file paths to read from a manifest.
class FlowCache {
  FlowCache(this.inputs, {this.incremental = false});

  final GuardInputs inputs;
  final bool incremental;
  List<String>? changes;

  String _fingerprint(
    String bundle,
    List<String> command,
    String flutter,
    Map<String, String> dart,
  ) {
    final id = File(p.join(bundle, '.last_build_id')).readAsStringSync();
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const FormatException('Unknown Flutter build ID');
    }
    final tool = p.dirname(p.dirname(bundle));
    final dir = Directory(p.join(tool, 'flutter_build', id));
    final deps = <String>{};
    final outputs = <String>{};
    final stamps = dir.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.stamp'),
    );
    for (final stamp in stamps) {
      final data = jsonDecode(stamp.readAsStringSync()) as Map;
      // Windows mixes / and \ in these. Compare one spelling.
      deps.addAll((data['inputs'] as List).cast<String>().map(p.normalize));
      outputs.addAll((data['outputs'] as List).cast<String>().map(p.normalize));
    }
    final kernel = p.normalize(p.join(bundle, 'kernel_blob.bin'));
    const flag = '-dTargetFile=';
    final target = command
        .firstWhere((e) => e.startsWith(flag))
        .substring(flag.length);
    if (!outputs.contains(kernel) ||
        !deps.contains(p.normalize(p.join(p.dirname(tool), target)))) {
      throw const FormatException('Incomplete build stamps');
    }
    deps.removeWhere((file) => p.isWithin(dir.path, file));
    deps.addAll([
      for (final file in Directory(
        bundle,
      ).listSync(recursive: true, followLinks: false))
        if (file is File) p.normalize(file.path),
      for (final name in [
        'engine.stamp',
        'flutter_tools.snapshot',
        'dart-sdk/version',
        'dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot',
        'artifacts/engine/common/flutter_patched_sdk/platform_strong.dill',
      ])
        p.normalize(p.join(flutter, 'bin/cache', name)),
    ]);
    final digests = SplayTreeMap<String, String>.of(inputs.files);
    for (final file in deps) {
      if (!inputs.dart.containsKey(file)) {
        digests.putIfAbsent(file, () => guardDigest(File(file)));
      }
    }
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              command,
              Platform.version,
              // A fresh agent request ID and guard tracing don't enter
              // the build. Keep the rest, including build hook inputs.
              SplayTreeMap.of(Platform.environment)
                ..remove('CODEX_TOOL_CALL_ID')
                ..remove('FP_GUARD_TRACE')
                ..remove('FP_GUARD_IDLE_SECONDS'),
              digests,
              SplayTreeMap.of(dart),
            ]),
          ),
        )
        .toString();
  }

  bool reuse(String bundle, List<String> command, String flutter) {
    final manifest = File('$bundle.json');
    if (!inputs.cacheable || !manifest.existsSync()) return false;
    try {
      final data = jsonDecode(manifest.readAsStringSync()) as Map;
      final dart = (data['dart'] as Map).cast<String, String>();
      final changed = inputs.since(dart);
      if (changed.isNotEmpty &&
          (!incremental ||
              changed.any(
                (k) => !dart.containsKey(k) || !inputs.dart.containsKey(k),
              ))) {
        return false;
      }
      if (data['hash'] != _fingerprint(bundle, command, flutter, dart)) {
        return false;
      }
      changes = changed;
      return true;
    } catch (_) {
      return false;
    }
  }

  void save(String bundle, List<String> command, String flutter) {
    if (!inputs.cacheable) return;
    final temp = File('$bundle.json.tmp');
    try {
      final after = GuardInputs(inputs.root, inputs.config);
      if (after.rebuild(inputs) || after.changed(inputs).isNotEmpty) return;
      final hash = _fingerprint(bundle, command, flutter, inputs.dart);
      temp.writeAsStringSync(jsonEncode({'hash': hash, 'dart': inputs.dart}));
      temp.renameSync('$bundle.json');
    } catch (_) {
      // Missing or unfamiliar Flutter stamps: fall back to Flutter assembly.
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }
}
