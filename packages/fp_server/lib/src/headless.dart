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

/// Only replace a plain Flutter debug run we can reproduce in full.
/// [headlessCommand] already moved its wrapped target to the last two slots.
List<String>? cachedHeadlessDefines(List<String> command) {
  if (command.length < 5 || command[0] != 'flutter' || command[1] != 'run') {
    return null;
  }
  final defines = <String>[];
  var device = false;
  final end = command.length - 2;
  for (var i = 2; i < end; i++) {
    final flag = command[i];
    if (flag == '--debug' || flag == '--no-pub') continue;
    if (!device &&
        (flag == '-d' || flag == '--device-id') &&
        i + 1 < end &&
        command[i + 1] == headlessFlutterDevice) {
      device = true;
      i++;
    } else if (!device && flag == '--device-id=$headlessFlutterDevice') {
      device = true;
    } else if ((flag == '--dart-define' || flag == '-D') && i + 1 < end) {
      defines.add(command[++i]);
    } else if (flag.startsWith('--dart-define=')) {
      defines.add(flag.substring('--dart-define='.length));
    } else {
      return null;
    }
  }
  return device && defines.every((d) => d.indexOf('=') > 0) ? defines : null;
}

/// flutter run builds the tester into a random temporary output folder.
/// Only discard a generated build whose kernel went into *this* command's
/// private temp folder. Never guess from timestamps or remove other builds.
void cleanTesterBuild(Directory root, Directory temp) {
  final builds = Directory(p.join(root.path, '.dart_tool', 'flutter_build'));
  if (!builds.existsSync()) return;
  for (final dir
      in builds.listSync(followLinks: false).whereType<Directory>()) {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(p.basename(dir.path))) continue;
    try {
      final stamp = File(p.join(dir.path, 'copy_flutter_bundle.stamp'));
      if (!stamp.existsSync()) continue;
      if (jsonDecode(stamp.readAsStringSync()) case {
        'outputs': final List outputs,
      }) {
        if (outputs.whereType<String>().any(
          (out) =>
              p.basename(out) == 'kernel_blob.bin' &&
              p.basename(p.dirname(out)).startsWith('flutter_tester.') &&
              p.isWithin(temp.path, p.normalize(out)),
        )) {
          dir.deleteSync(recursive: true);
        }
      }
    } on FormatException {
      // Unknown stamp or a concurrent build in progress.
    } on FileSystemException {
      // A file may still be in use.
    }
  }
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

/// The supervisor runs [runHeadlessApp] itself for this command.
const headlessFlag = '--run-headless';

/// Run the test shell with a stable output directory. Flutter run makes
/// a random directory, giving every launch a different build cache key.
Future<int> runHeadlessApp(
  Directory root,
  String device,
  List<String> defines,
  IOSink log,
  Map<String, String> tempEnvironment,
) async {
  final data = headlessData(root, device);
  final kernel = File(p.join(data, 'app.dill'));
  Directory(data).createSync(recursive: true);
  final flutter = _flutterRoot(root);
  final tool = p.join(
    flutter,
    'bin',
    Platform.isWindows ? 'flutter.bat' : 'flutter',
  );
  final shell = File(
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
  final started = <Process>[];
  final drains = <Future<void>>[];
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
    drains.add(process.stderr.forEach(log.add));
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
    final bundle = p.join(_folderIn(root), 'bundle');
    // One build at a time: every run writes the same bundle. The kernel is
    // copied, as a running shell has its own mapped into memory.
    final lock = File(
      p.join(_folderIn(root), 'build.lock'),
    ).openSync(mode: FileMode.write);
    try {
      await lock.lock(FileLock.blockingExclusive);
      final build = await start([
        tool,
        'assemble',
        '--output=$bundle',
        '-dTargetPlatform=$headlessFlutterDevice',
        '-dTargetFile=${_target(root)}',
        '-dBuildMode=debug',
        '-dTrackWidgetCreation=true',
        if (defines.isNotEmpty)
          '-dDartDefines=${defines.map((d) => base64Encode(utf8.encode(d))).join(',')}',
        'copy_flutter_bundle',
      ]);
      await build.stdout.forEach(log.add);
      final code = await build.exitCode;
      if (code != 0) return code;
      File(p.join(bundle, 'kernel_blob.bin')).copySync(kernel.path);
    } finally {
      lock.closeSync();
    }
    if (!shell.existsSync()) {
      log.writeln('${shell.path} is missing: run "flutter precache".');
      return 1;
    }
    final app = await start(
      [
        shell.path,
        '--run-forever',
        '--non-interactive',
        '--enable-dart-profiling',
        '--packages=${_packageConfig(root).path}',
        '--flutter-assets-dir=$bundle',
        kernel.path,
      ],
      environment: {...tempEnvironment, 'FLUTTER_TEST': 'true'},
    );
    final uri = Completer<String?>();
    drains.add(
      app.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .forEach((line) {
            log.writeln(line);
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
      tool,
      'attach',
      '-d',
      headlessFlutterDevice,
      '--debug-url=$address',
      for (final define in defines) '--dart-define=$define',
      '-t',
      _target(root),
    ]);
    drains.add(attach.stdout.forEach(log.add));
    return await Future.any([app.exitCode, attach.exitCode]);
  } finally {
    stopAll();
    await Future.wait(drains);
    // This is a private copy, never a cache input. Preserve the bundle
    // and the slot's preferences, not another full kernel per stopped app.
    try {
      if (kernel.existsSync()) kernel.deleteSync();
    } on FileSystemException {
      // Windows may still have the shell's mapping open.
    }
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
  // Foundation 2.6 uses Objective-C interop by default. The test shell has
  // no native classes. Select the channel clients HeadlessPlugins answers,
  // only for versions that ship the interop bindings.
  final foundation = packages['shared_preferences_foundation'];
  final channelPrefs =
      Platform.isMacOS &&
      foundation != null &&
      File.fromUri(
        foundation.resolve('src/messages.native_interop.g.dart'),
      ).existsSync();
  return '''
// Written by FlutterPilot's launch_app(device: "headless").
// ignore_for_file: type=lint
import 'package:fp_sdk/headless.dart';
${channelPrefs ? '''
import 'package:shared_preferences_foundation/shared_preferences_foundation.dart';
import 'package:shared_preferences_foundation/src/messages.g.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
''' : ''}${sqflite ? '''
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as sqflite_ffi;
''' : ''}import ${_literal(import)} as app;

Future<void> main() async {
${channelPrefs ? '''
  SharedPreferencesStorePlatform.instance =
      SharedPreferencesFoundation(api: LegacyUserDefaultsApi());
  SharedPreferencesAsyncPlatform.instance =
      SharedPreferencesAsyncFoundation(api: UserDefaultsApi());
''' : ''}${sqflite ? '''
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
