/// Whether the running app still runs the code on disk. In field sessions an
/// agent checked out a PR and tested it against an app still running main,
/// and others rebuilt the app when a hot reload would have loaded the edit.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:vm_service/vm_service.dart';

import 'headless.dart';
import 'reload_failure.dart';
import 'session_trace.dart';

typedef AppSource = ({
  String root,
  String isolateId,
  DateTime isolateStarted,
  DateTime appStarted,
});

/// getIsolate includes the entire library list. Only the entry point and
/// start times are needed here, and they last for the life of the isolate.
/// A successful SDK snapshot or ping proves that isolate is still running. Without
/// that evidence (launch checks, zero-code), always query the VM.
class FreshnessSource {
  int? _generation;
  VmService? _service;
  int _revision = 0;
  AppSource? _source;

  void reset() {
    _revision++;
    _service = null;
    _source = null;
  }

  Future<AppSource?> resolve(
    VmService vm, {
    required int generation,
    String? respondingIsolate,
    (VM, Isolate)? discovered,
  }) async {
    // A rediscovery after a rejected ping supersedes cached data, even
    // on transports that recycle isolate IDs.
    if (discovered == null &&
        identical(_service, vm) &&
        respondingIsolate != null &&
        _generation == generation &&
        _source?.isolateId == respondingIsolate) {
      return _source;
    }
    final revision = ++_revision;
    // If rediscovery fails, the next ping must not revive older metadata
    // for an isolate ID that the transport may have recycled.
    _source = null;
    final info = discovered?.$1 ?? await vm.getVM();
    final vmStart = info.startTime;
    if (vmStart == null) return null;
    final isolates = info.isolates ?? const <IsolateRef>[];
    // A worker isolate may have a different package root. Prefer the
    // isolate that served the snapshot even if a worker is listed first.
    final candidates = respondingIsolate == null
        ? isolates
        : isolates.where((ref) => ref.id == respondingIsolate);
    for (final ref in candidates) {
      final id = ref.id;
      if (id == null) continue;
      // A cold reload just read the isolate to find its extensions.
      final isolate = discovered != null && discovered.$2.id == id
          ? discovered.$2
          : await SessionTrace.time('getIsolate', () => vm.getIsolate(id));
      var uri = appRootLibrary(isolate);
      if (uri != null && uri.startsWith('package:')) {
        uri = (await vm.lookupResolvedPackageUris(id, [uri])).uris?.firstOrNull;
      }
      if (uri == null || !uri.startsWith('file:')) continue;
      final root = projectRootOfFile(Uri.parse(uri).toFilePath());
      final start = isolate.startTime;
      if (root == null || start == null) continue;
      // A restart or newer lookup can finish while VM reads are pending.
      if (revision != _revision) return null;
      _service = vm;
      _generation = generation;
      return _source = (
        root: root,
        isolateId: id,
        isolateStarted: DateTime.fromMillisecondsSinceEpoch(start),
        appStarted: DateTime.fromMillisecondsSinceEpoch(vmStart),
      );
    }
    return null;
  }
}

/// Files a hot reload or restart cannot load: a change means building the
/// app again. Relative to the app folder.
const relaunchFiles = [
  'pubspec.yaml',
  'pubspec.lock',
  'ios/Podfile.lock',
  'ios/Runner/Info.plist',
  'macos/Podfile.lock',
  'macos/Runner/Info.plist',
  'macos/Runner/DebugProfile.entitlements',
  'android/build.gradle',
  'android/build.gradle.kts',
  'android/app/build.gradle',
  'android/app/build.gradle.kts',
  'android/app/src/main/AndroidManifest.xml',
  'linux/CMakeLists.txt',
  'windows/CMakeLists.txt',
  'web/index.html',
];

/// What changed on disk since the app loaded it.
class CodeFreshness {
  const CodeFreshness({required this.dart, required this.relaunch});

  /// Dart files edited since the last hot reload, restart or launch.
  final List<String> dart;

  /// [relaunchFiles] changed since the app was built and started.
  final List<String> relaunch;

  bool get fresh => dart.isEmpty && relaunch.isEmpty;

  /// One line for the app summary, or null when the app runs what is on
  /// disk. [hotReload] is false for a profile build.
  String? note({required bool hotReload}) {
    if (relaunch.isNotEmpty) {
      return '${_list(relaunch)} changed since the app was built: a hot '
          'reload cannot load that. launch_app(relaunch: true) builds it '
          'again.';
    }
    if (dart.isEmpty) return null;
    final files =
        '${dart.length} Dart file${dart.length == 1 ? '' : 's'} '
        '(${_list(dart)}) edited since the app loaded its code';
    return hotReload
        ? '$files: the app is running the old code. hot_reload loads it '
              '(restart: true after a git checkout or for main()/initializers).'
        : '$files, and a profile build cannot hot reload: '
              'launch_app(relaunch: true) builds it again.';
  }

  static String _list(List<String> files) => files.length <= 3
      ? files.join(', ')
      : '${files.take(3).join(', ')}, +${files.length - 3}';
}

final _buildsWidgets = RegExp(r'\bWidget\s+build\w*\s*\(');

/// The [files] whose own code draws widgets, relative to [root]: the ones a
/// look at the screen can tell something about.
List<String> widgetFilesIn(Iterable<String> files, String root) {
  final prefix = '${root.replaceAll(r'\', '/')}/';
  return [
    for (final path in files)
      if (_draws(path))
        path
            .replaceAll(r'\', '/')
            .replaceFirst(RegExp('^${RegExp.escape(prefix)}'), ''),
  ];
}

bool _draws(String path) {
  try {
    return _buildsWidgets.hasMatch(File(path).readAsStringSync());
  } on FileSystemException {
    return false;
  }
}

/// What a reload that found nothing wrong did not look at.
String notOnScreenNote(List<String> files) => files.isEmpty
    ? ''
    : ' Not checked, as nothing from ${files.length == 1 ? 'it' : 'them'} is '
          'on this screen: ${CodeFreshness._list(files)}.';

/// Compares [root] with a running app: Dart files newer than [codeLoaded]
/// (the last reload, restart or launch) and [relaunchFiles] newer than
/// [appStarted].
CodeFreshness codeFreshness(
  String root, {
  required DateTime codeLoaded,
  required DateTime appStarted,
}) {
  // With forward slashes, the way app files are named everywhere else in a
  // tool's answer: `Directory.list` gives `lib\ui\tile.dart` on Windows
  // (field test #341).
  String relative(String path) {
    final posix = path.replaceAll(r'\', '/');
    final prefix = '${root.replaceAll(r'\', '/')}/';
    return posix.startsWith(prefix) ? posix.substring(prefix.length) : posix;
  }

  // The build itself writes files a moment before the app starts.
  final builtBy = appStarted.add(const Duration(seconds: 2));
  final relaunch = <String>[];
  // Pub writes the shared lockfile beside the workspace's .dart_tool.
  // A standalone app nested in another project keeps its own lockfile.
  final files = [...relaunchFiles];
  if (File('$root/.dart_tool/pub/workspace_ref.json').existsSync()) {
    try {
      final workspace = headlessPackageConfig(Directory(root)).parent.parent;
      if (!p.equals(workspace.path, p.absolute(root))) {
        files.add(
          p.relative(p.join(workspace.path, 'pubspec.lock'), from: root),
        );
      }
    } on FormatException {
      // No package config yet. Still report edits in the app.
    }
  }
  for (final name in files) {
    try {
      final stat = FileStat.statSync('$root/$name');
      if (stat.type == FileSystemEntityType.file &&
          stat.modified.isAfter(builtBy)) {
        relaunch.add(name.replaceAll(r'\', '/'));
      }
    } catch (_) {}
  }
  return CodeFreshness(
    dart: [
      for (final path in dartFilesChangedSince(
        root,
        codeLoaded.add(const Duration(seconds: 1)),
      ))
        relative(path),
    ],
    relaunch: relaunch,
  );
}
