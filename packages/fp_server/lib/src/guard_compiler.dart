import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'headless.dart';

export 'guard_inputs.dart';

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

  // Seed the incremental compiler while the shells use the assembled
  // kernel. Never replace it behind their backs, even with identical code.
  Future<void> prime() async {
    await _start();
    _process!.stdin.writeln('compile $main');
    await _result();
    output.deleteSync();
  }

  Future<void> compile(List<String> changed) async {
    final key = 'fp-${DateTime.now().microsecondsSinceEpoch}';
    final input = _process!.stdin;
    input.writeln('reset');
    input.writeln('recompile $main $key');
    for (final path in changed) {
      input.writeln(File(path).uri);
    }
    input.writeln(key);
    await _result();
    output.renameSync(kernel.path);
  }

  Future<void> _result() async {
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
        return;
      } else if (line != boundary && messages.length < 12) {
        messages.add(line);
      }
    }
    throw StateError('Flutter compiler exited. $_lastError');
  }
}
