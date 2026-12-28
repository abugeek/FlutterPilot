/// `launch_app(device: "headless")`: the app on Flutter's own test shell
/// (`flutter run -d flutter-tester`). No window, no Xcode or Gradle build,
/// and as many side by side as there is memory for ("headless-2", ...).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:vm_service/vm_service.dart';

import 'start_command.dart';

const headless = 'headless';

/// The device `flutter run -d` knows the test shell by.
const headlessFlutterDevice = 'flutter-tester';

const _entrypoint = 'headless_main.dart';

/// A phone's, as most Flutter apps are: the shell's own is 800x600.
const headlessDefaultSize = (width: 390, height: 844);

final _name = RegExp(r'^headless(-[A-Za-z0-9_-]+)?$');

/// Whether [device] names a headless run: "headless", or "headless-..." for
/// one more beside it.
bool isHeadless(String? device) => device != null && _name.hasMatch(device);

/// What [vm] runs on: `headless`, or the operating system it reports (the
/// test shell reports the host's).
Future<String?> appPlatform(VmService service, VM vm) async {
  for (final ref in vm.isolates ?? const <IsolateRef>[]) {
    try {
      final root = (await service.getIsolate(ref.id!)).rootLib?.uri ?? '';
      if (root.endsWith('/$_entrypoint')) return headless;
    } catch (_) {
      // An isolate that ended meanwhile.
    }
  }
  return vm.operatingSystem;
}

String _folderIn(Directory root) =>
    p.join(p.normalize(root.absolute.path), '.dart_tool', 'flutterpilot');

/// The entrypoint every headless run of the app at [root] shares. Flutter
/// keeps a build per entrypoint, so with one each every run would compile the
/// whole app again.
String headlessEntrypointFile(Directory root) =>
    p.join(_folderIn(root), _entrypoint);

/// What the app stores in the run [device].
String headlessData(Directory root, String device) =>
    p.join(_folderIn(root), device);

/// Where the app's files go: a home folder of its own, so runs side by side
/// do not share a database and none touches the developer's.
Map<String, String> headlessEnvironment(Directory root, String device) {
  final data = headlessData(root, device);
  for (final dir in ['Documents', 'Library/Application Support', 'tmp']) {
    Directory(p.join(data, dir)).createSync(recursive: true);
  }
  return {
    'FLUTTERPILOT_DATA_DIR': data,
    // Foundation's (path_provider on macOS); HOME is left alone, as flutter
    // itself needs it.
    if (Platform.isMacOS) 'CFFIXED_USER_HOME': data,
    if (Platform.isLinux) 'XDG_DATA_HOME': data,
  };
}

/// [command] (which has `flutter-tester` as its device) with its target
/// wrapped in the SDK's headless entrypoint, written to [headlessEntrypointFile].
/// Throws a [FormatException] saying what the app lacks.
List<String> headlessCommand(Directory root, List<String> command) {
  var target = 'lib/main.dart';
  final rest = <String>[];
  for (var i = 0; i < command.length; i++) {
    final part = command[i];
    if ((part == '-t' || part == '--target') && i + 1 < command.length) {
      target = command[++i];
    } else if (part.startsWith('--target=')) {
      target = part.substring('--target='.length);
    } else {
      rest.add(part);
    }
  }
  writeHeadlessEntrypoint(root, target);
  return [...rest, '-t', _target(root)];
}

String _target(Directory root) =>
    p.relative(headlessEntrypointFile(root), from: root.absolute.path);

/// Untouched when it is right already: a new time stamp would build again.
void writeHeadlessEntrypoint(Directory root, String target) {
  final file = File(headlessEntrypointFile(root));
  final source = headlessEntrypoint(root, target);
  if (file.existsSync() && file.readAsStringSync() == source) return;
  file
    ..createSync(recursive: true)
    ..writeAsStringSync(source);
}

/// First argument of the invocation that is [runHeadlessApp].
const headlessFlag = '--run-headless';

/// One Flutter build for interactive launches and disposable flow shells.
class HeadlessBuild {
  HeadlessBuild(this.root);
  final Directory root;
  late final bundle = p.join(_folderIn(root), 'bundle');
  late final flutter = _flutterRoot(root);
  late final tool = p.join(
    flutter,
    'bin',
    Platform.isWindows ? 'flutter.bat' : 'flutter',
  );
  late final shell = File(
    p.join(
      flutter,
      'bin/cache/artifacts/engine',
      Platform.isMacOS
          ? 'darwin-x64'
          : Platform.isWindows
          ? 'windows-x64'
          : Platform.version.contains('arm64')
          ? 'linux-arm64'
          : 'linux-x64',
      Platform.isWindows ? 'flutter_tester.exe' : 'flutter_tester',
    ),
  );

  Future<int> assemble(
    Future<Process> Function(List<String>) start, {
    String? kernel,
    Directory? snapshot,
  }) async {
    // One build at a time: every run writes the same bundle. The kernel is
    // copied, as a running shell has its own mapped into memory.
    final lock = File(
      p.join(_folderIn(root), 'build.lock'),
    ).openSync(mode: FileMode.write);
    try {
      await lock.lock(FileLock.blockingExclusive);
      if (snapshot != null) {
        writeHeadlessEntrypoint(root, 'lib/main.dart');
        if (!File.fromUri(
          _packages(root)['fp_sdk']!.resolve('src/headless_flow.dart'),
        ).existsSync()) {
          throw const FormatException('Update fp_sdk before running flows.');
        }
      }
      final build = await start([
        tool,
        'assemble',
        '--output=$bundle',
        '-dTargetPlatform=$headlessFlutterDevice',
        '-dTargetFile=${_target(root)}',
        '-dBuildMode=debug',
        '-dTrackWidgetCreation=true',
        'copy_flutter_bundle',
      ]);
      await build.stdout.forEach(stdout.add);
      final code = await build.exitCode;
      if (code != 0) return code;
      if (snapshot != null) {
        // A later interactive launch may rebuild while workers are running.
        for (final file in Directory(
          bundle,
        ).listSync(recursive: true, followLinks: false)) {
          if (file is! File) continue;
          final dest = File(
            p.join(snapshot.path, p.relative(file.path, from: bundle)),
          );
          dest.parent.createSync(recursive: true);
          file.copySync(dest.path);
        }
      } else {
        File(p.join(bundle, 'kernel_blob.bin')).copySync(kernel!);
      }
    } finally {
      lock.closeSync();
    }
    if (!shell.existsSync()) {
      stderr.writeln('${shell.path} is missing: run "flutter precache".');
      return 1;
    }

    return 0;
  }

  List<String> command(String bundle, String kernel) => [
    shell.path,
    '--run-forever',
    '--non-interactive',
    '--enable-dart-profiling',
    '--packages=${_packageConfig(root).path}',
    '--flutter-assets-dir=$bundle',
    kernel,
  ];
}

/// Builds and runs the app at `args[0]` as the headless run `args[1]`, until
/// it ends: what `flutter run -d flutter-tester` does, in 3 s for an app
/// built before where that takes 30. It builds into a random folder every
/// time, so its build cache never matches (and grows by the size of the app).
Future<int> runHeadlessApp(List<String> args) async {
  final root = Directory(args[0]);
  final data = headlessData(root, args[1]);
  Directory(data).createSync(recursive: true);
  final build = HeadlessBuild(root);
  final started = <Process>[];
  Future<Process> start(
    List<String> command, {
    Map<String, String>? environment,
  }) async {
    final process = await startProgram(
      command,
      workingDirectory: root.path,
      environment: environment,
    );
    started.add(process);
    unawaited(process.stderr.forEach(stderr.add));
    return process;
  }

  void stopAll() {
    for (final process in started) {
      process.kill();
    }
  }

  final signals = [
    ProcessSignal.sigint,
    if (!Platform.isWindows) ProcessSignal.sigterm,
  ].map((s) => s.watch().listen((_) => stopAll())).toList();
  try {
    final kernel = p.join(data, 'app.dill');
    final code = await build.assemble(start, kernel: kernel);
    if (code != 0) return code;
    final app = await start(
      build.command(build.bundle, kernel),
      environment: {'FLUTTER_TEST': 'true'},
    );
    final uri = Completer<String?>();
    unawaited(
      app.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .forEach((line) {
            stdout.writeln(line);
            final found = _shellUri.firstMatch(line)?.group(1);
            if (found != null && !uri.isCompleted) uri.complete(found);
          })
          .whenComplete(() {
            if (!uri.isCompleted) uri.complete(null);
          }),
    );
    final address = await uri.future;
    if (address == null) return await app.exitCode;
    // Hot reload and restart: services of flutter_tools, which this starts.
    final attach = await start([
      build.tool,
      'attach',
      '-d',
      headlessFlutterDevice,
      '--debug-url=$address',
      '-t',
      _target(root),
    ]);
    unawaited(attach.stdout.forEach(stdout.add));
    return await Future.any([app.exitCode, attach.exitCode]);
  } finally {
    stopAll();
    for (final signal in signals) {
      await signal.cancel();
    }
  }
}

final _shellUri = RegExp(r'listening on (http\S+)');

String headlessEntrypoint(Directory root, String target) {
  final packages = _packages(root);
  final sdk = packages['fp_sdk'];
  if (sdk == null) {
    throw const FormatException(
      'A headless run needs fp_sdk in the app: run "fp init" in its folder.',
    );
  }
  if (!File.fromUri(sdk.resolve('headless.dart')).existsSync()) {
    throw const FormatException(
      'The app\'s fp_sdk is too old for a headless run: run "fp upgrade" in '
      'its folder.',
    );
  }
  final main = p.normalize(p.join(root.absolute.path, target));
  final lib = p.join(p.normalize(root.absolute.path), 'lib');
  // Under lib/ a file must be imported as package:, or the app would have
  // two copies of it.
  final import = p.isWithin(lib, main)
      ? 'package:${_appName(root)}/${p.url.joinAll(p.split(p.relative(main, from: lib)))}'
      : p.url.joinAll(p.split(p.relative(main, from: _folderIn(root))));
  final sqflite =
      packages.containsKey('sqflite') &&
      packages.containsKey('sqflite_common_ffi');
  return '''
// Written by FlutterPilot's launch_app(device: "headless").
// ignore_for_file: type=lint
import 'package:fp_sdk/headless.dart';
${sqflite ? '''
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as sqflite_ffi;
''' : ''}import ${_literal(import)} as app;

Future<void> main() async {
${sqflite ? '''
  sqflite.databaseFactoryOrNull = sqflite_ffi.databaseFactoryFfi;
  await sqflite.databaseFactory.setDatabasesPath('\$headlessDataDir/databases');
''' : ''}  runHeadless(app.main);
}
''';
}

/// The library with the app's `main`; for a headless run the app's own, not
/// the one written around it.
String? appRootLibrary(Isolate isolate) {
  final uri = isolate.rootLib?.uri;
  return uri != null && uri.startsWith('file:')
      ? headlessTarget(Uri.parse(uri).toFilePath()) ?? uri
      : uri;
}

/// The app's own entrypoint, as a package import, when [file] is the one
/// [headlessEntrypoint] wrote around it.
String? headlessTarget(String file) {
  if (p.basename(file) != _entrypoint) return null;
  try {
    return RegExp(
      r"^import '(package:[^']+)' as app;$",
      multiLine: true,
    ).firstMatch(File(file).readAsStringSync())?.group(1);
  } on FileSystemException {
    return null;
  }
}

/// What to add to a launch's answer: a plugin known not to work as the app is.
String? headlessNote(Directory root) {
  final packages = _packages(root);
  return packages.containsKey('sqflite') &&
          !packages.containsKey('sqflite_common_ffi')
      ? 'sqflite has no native side here: "flutter pub add --dev '
            'sqflite_common_ffi" and launch again, and it runs on that.'
      : null;
}

/// Gives a headless app the viewport [width]x[height], as the engine reports
/// a resized window: constraints, MediaQuery and screenshots all follow. The
/// shell has no window to resize, so dart:ui is told directly. The app hears
/// of it from a timer: called from here, a layout error's stack would hold a
/// frame of this expression, which Flutter cannot parse.
Future<void> resizeHeadless(
  VmService service,
  String isolateId, {
  required int width,
  required int height,
}) async {
  final isolate = await service.getIsolate(isolateId);
  final ui = isolate.libraries!.firstWhere((l) => l.uri == 'dart:ui').id!;
  final result = await service.evaluate(
    isolateId,
    ui,
    '''
(() {
  final d = PlatformDispatcher.instance;
  final v = d.views.first;
  final r = v.devicePixelRatio;
  final s = Size($width.0 * r, $height.0 * r);
  v._viewConfiguration = _ViewConfiguration(devicePixelRatio: r, size: s,
      viewConstraints: ViewConstraints.tight(s));
  d._onMetricsChangedZone.createTimer(Duration.zero, d._onMetricsChanged!);
})()'''
        .replaceAll('\n', ' '),
  );
  if (result is ErrorRef) throw StateError(result.message ?? 'evaluate failed');
}

String _literal(String text) =>
    "'${text.replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll(r'$', r'\$')}'";

String _appName(Directory root) =>
    RegExp(r'^name:\s*([\w]+)', multiLine: true)
        .firstMatch(File(p.join(root.path, 'pubspec.yaml')).readAsStringSync())
        ?.group(1) ??
    (throw const FormatException('pubspec.yaml has no name.'));

/// Each package the app resolves, with its lib folder. A workspace member's
/// packages are resolved in a folder above it.
Map<String, Uri> _packages(Directory root) {
  final file = _packageConfig(root);
  final json = jsonDecode(file.readAsStringSync()) as Map;
  return {
    for (final package in (json['packages'] as List).cast<Map>())
      package['name'] as String: file.uri
          .resolve(_folder('${package['rootUri']}'))
          .resolve(_folder('${package['packageUri'] ?? 'lib/'}')),
  };
}

/// The folder of the Flutter SDK the app was resolved with.
String _flutterRoot(Directory root) {
  final flutter = _packages(root)['flutter'];
  if (flutter == null) {
    throw const FormatException('The app does not depend on Flutter.');
  }
  // <sdk>/packages/flutter/lib/
  return p.normalize(p.join(flutter.toFilePath(), '..', '..', '..'));
}

File _packageConfig(Directory root) {
  for (var dir = root.absolute; ; dir = dir.parent) {
    final file = File(p.join(dir.path, '.dart_tool', 'package_config.json'));
    if (file.existsSync()) return file;
    if (dir.parent.path == dir.path) {
      throw const FormatException(
        'The app\'s packages are not resolved: run "flutter pub get".',
      );
    }
  }
}

String _folder(String uri) => uri.endsWith('/') ? uri : '$uri/';
