import 'dart:io';

import 'package:path/path.dart' as p;

/// The `dart` to run commands with. Under `dart run` or a pub-global install
/// that is the one running this CLI; a compiled `fp` is not a Dart, so it
/// takes Flutter's, else the one on PATH.
String get dartExecutable => findDart(
  running: Platform.resolvedExecutable,
  environment: Platform.environment,
);

String findDart({
  required String running,
  required Map<String, String> environment,
}) {
  if (p.basenameWithoutExtension(running) == 'dart') return running;
  final exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final path = environment.entries
      .where((e) => e.key.toUpperCase() == 'PATH')
      .map((e) => e.value)
      .firstOrNull;
  final bins = [
    if (environment['FLUTTER_ROOT'] case final root?) p.join(root, 'bin'),
    ...?path?.split(Platform.isWindows ? ';' : ':'),
  ];
  for (final bin in bins) {
    if (bin.isEmpty) continue;
    // Flutter's bin/dart is a script on Windows, which Process.run cannot
    // start by name; the SDK it wraps is beside it.
    for (final candidate in [
      p.join(bin, 'cache', 'dart-sdk', 'bin', exe),
      p.join(bin, exe),
    ]) {
      if (File(candidate).existsSync()) return candidate;
    }
  }
  return 'dart';
}
