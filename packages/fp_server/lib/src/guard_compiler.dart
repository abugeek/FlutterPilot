import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'headless.dart';

/// Snapshot local inputs, not the build, test results or SDK/pub cache.
/// Compare sets as well as contents: deletions and checkout with old mtimes
/// must invalidate the resident compiler too.
class GuardInputs {
  final files = <String, String>{};
  final dart = <String, String>{};
  final scenarios = <String, String>{};

  GuardInputs(Directory root, File config) {
    void add(File f, {bool fixture = false, bool library = false}) {
      final path = p.normalize(f.absolute.path);
      final source = library && path.endsWith('.dart');
      final stat = f.statSync();
      final inputs = fixture
          ? scenarios
          : source
          ? dart
          : files;
      inputs[path] = source || stat.size < 1024 * 1024
          ? sha256.convert(f.readAsBytesSync()).toString()
          : '${stat.size}:${stat.modified.microsecondsSinceEpoch}';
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
            scan(entry, library: library || (top && name == 'lib'), top: false);
          }
        } else if (entry is File && p.basename(entry.path) != '.git') {
          add(entry, library: library);
        }
      }
    }

    add(config);
    final packages = jsonDecode(config.readAsStringSync())['packages'] as List;
    for (final package in packages) {
      final uri = package['rootUri'] as String;
      if (uri.startsWith('../') && uri != '../') {
        scan(Directory.fromUri(config.uri.resolve(uri)));
      }
    }
    scan(root);
    final launch = File(p.join(root.path, 'flutterpilot', 'launch.json'));
    if (launch.existsSync()) add(launch);
    for (final name in ['scenarios', 'flows']) {
      final dir = Directory(p.join(root.path, 'flutterpilot', name));
      if (dir.existsSync()) {
        for (final file in dir.listSync(followLinks: false).whereType<File>()) {
          if (file.path.endsWith('.json')) add(file, fixture: true);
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

  List<String> changed(GuardInputs old) => [
    for (final k in {...dart.keys, ...old.dart.keys})
      if (dart[k] != old.dart[k]) k,
  ];
}

/// The reset + recompile protocol Flutter uses for a hot restart. Produce
/// one FULL kernel, shared by all the views. Never write over a mapped file.
class GuardCompiler {
  GuardCompiler(this.build, this.snapshot);

  final HeadlessBuild build;
  final Directory snapshot;
  late final main = File(p.join(build.root.path, build.target)).uri;
  late final output = File(p.join(snapshot.path, 'restart.dill'));
  late final kernel = File(p.join(snapshot.path, 'kernel_blob.bin'));
  Process? _process;
  int? get processId => _process?.pid;
  late final StreamIterator<String> _lines;
  String _lastError = '';

  Future<void> _start() async {
    final cache = p.join(build.flutter, 'bin', 'cache');
    final bin = p.join(cache, 'dart-sdk', 'bin');
    final registrant = File(
      p.join(
        build.root.path,
        '.dart_tool',
        'flutter_build',
        'dart_plugin_registrant.dart',
      ),
    );
    final process = _process = await build.startChild([
      p.join(bin, Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime'),
      p.join(bin, 'snapshots', 'frontend_server_aot.dart.snapshot'),
      '--sdk-root',
      p.join(cache, 'artifacts', 'engine', 'common', 'flutter_patched_sdk') +
          p.separator,
      '--target=flutter',
      '--incremental',
      '--no-print-incremental-dependencies',
      '-Ddart.vm.product=false',
      '-Ddart.vm.profile=false',
      for (final d in build.defines) '-D$d',
      '--enable-asserts',
      '--track-creation-locations',
      '--packages',
      build.packageConfig.path,
      '--output-dill',
      output.path,
      if (registrant.existsSync()) ...[
        '--source',
        registrant.uri.toString(),
        '--source',
        'package:flutter/src/dart_plugin_registrant.dart',
        '-Dflutter.dart_plugin_registrant=${registrant.uri}',
      ],
      '--verbosity=error',
      '--initialize-from-dill',
      kernel.path,
    ]);
    const decoder = Utf8Decoder(allowMalformed: true);
    process.stderr.transform(decoder).listen((s) => _lastError = s);
    _lines = StreamIterator(
      process.stdout.transform(decoder).transform(const LineSplitter()),
    );
    unawaited(process.stdin.done.catchError((_) {}));
  }

  Future<void> compile(List<String> changed) async {
    if (_process == null) {
      await _start();
      _process!.stdin.writeln('compile $main');
    } else {
      final key = 'fp-${DateTime.now().microsecondsSinceEpoch}';
      final input = _process!.stdin;
      input.writeln('reset');
      input.writeln('recompile $main $key');
      for (final path in changed) {
        input.writeln(File(path).uri);
      }
      input.writeln(key);
    }
    String? boundary;
    final messages = <String>[];
    while (await _lines.moveNext()) {
      final line = _lines.current;
      if (boundary == null && line.startsWith('result ')) {
        boundary = line.substring(7);
      } else if (boundary != null && line.startsWith('$boundary ')) {
        if (line != '$boundary ${output.path} 0') {
          throw FormatException('Compile failed. ${messages.join("\n")}');
        }
        _process!.stdin.writeln('accept');
        output.renameSync(kernel.path);
        return;
      } else if (line != boundary && messages.length < 12) {
        messages.add(line);
      }
    }
    throw StateError('Flutter compiler exited. $_lastError');
  }
}
