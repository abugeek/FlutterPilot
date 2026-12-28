import 'dart:async';
import 'dart:io';

/// Counts and outcomes of the reload-error fallback (task 10), for an explicit
/// diagnostic run. It carries **no** file contents, compiler messages, paths,
/// tokens or arguments, so it is safe to aggregate and share.
class CompileFallbackEvent {
  const CompileFallbackEvent({
    required this.outcome,
    required this.durationMs,
    required this.files,
    this.fromLog = false,
    this.timedOut = false,
  });

  /// `log-errors` (launch_app's own log had them), `no-changed-files`,
  /// `analyzer-errors`, `analyzer-clean`, or `analyzer-failed` (timeout or a
  /// process error).
  final String outcome;

  /// Wall time spent on the fallback from the moment it starts work.
  final int durationMs;

  /// How many changed files were handed to the analyzer (a count, not names).
  final int files;

  /// Whether the errors came from the supervised `flutter run` log.
  final bool fromLog;

  /// Whether the analyzer did not finish inside its deadline.
  final bool timedOut;

  Map<String, Object?> toMetadata() => {
    'outcome': outcome,
    'durationMs': durationMs,
    'files': files,
    'fromLog': fromLog,
    'timedOut': timedOut,
  };
}

/// Opt-in sink for [CompileFallbackEvent]s. **Null by default**, so a normal
/// server records nothing; a diagnostic run or a test sets it explicitly.
void Function(CompileFallbackEvent event)? compileFallbackObserver;

/// Delivers [event] to [compileFallbackObserver] when one is installed.
void reportCompileFallback(CompileFallbackEvent event) {
  final observer = compileFallbackObserver;
  if (observer != null) observer(event);
}

/// The analyzer half of the reload-error fallback: the Dart files changed under
/// [root] since [since], analyzed with `dart analyze --format=machine` and
/// reduced to actionable errors; then the files that import them when they
/// have none.
/// Returns `''` when nothing changed, when the analyzer found nothing
/// actionable, or when it failed or timed out.
///
/// [runner] is injected so a test can prove every branch — including the
/// timeout and process-failure cleanup — without a live app or a real analyzer.
/// On failure the caller keeps its existing behavior (an empty `compileErrors`).
Future<String> analyzerFallbackErrors({
  required String root,
  required DateTime since,
  required Future<ProcessResult> Function(
    List<String> command, {
    String? workingDirectory,
  })
  runner,
  int maxFiles = 20,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final files = dartFilesChangedSince(root, since, max: maxFiles);
  if (files.isEmpty) {
    reportCompileFallback(
      const CompileFallbackEvent(
        outcome: 'no-changed-files',
        durationMs: 0,
        files: 0,
      ),
    );
    return '';
  }
  final clock = Stopwatch()..start();
  Future<String> analyze(List<String> targets) async {
    final result = await runner([
      'dart',
      'analyze',
      '--format=machine',
      ...targets,
    ], workingDirectory: root).timeout(timeout - clock.elapsed);
    return analyzerErrorsIn('${result.stdout}\n${result.stderr}', root);
  }

  try {
    var text = await analyze(files);
    // Nothing wrong in the edited files: a rename breaks the callers, in
    // files that were not touched.
    if (text.isEmpty) {
      final callers = importersOf(root, files);
      if (callers.isNotEmpty) text = await analyze(callers);
    }
    reportCompileFallback(
      CompileFallbackEvent(
        outcome: text.isEmpty ? 'analyzer-clean' : 'analyzer-errors',
        durationMs: clock.elapsedMilliseconds,
        files: files.length,
      ),
    );
    return text;
  } catch (err) {
    reportCompileFallback(
      CompileFallbackEvent(
        outcome: 'analyzer-failed',
        durationMs: clock.elapsedMilliseconds,
        files: files.length,
        timedOut: err is TimeoutException,
      ),
    );
    return '';
  }
}

final _directive = RegExp(
  r'''^\s*(import|export|part)\s+(?:of\s+)?['"]([^'"]+\.dart)['"]''',
  multiLine: true,
);

/// The files under [root]'s `lib/` that import one of [files], also through
/// a file that exports it, at most [max]. Analyzing all of `lib/` instead
/// took 11 s for 375 files, and an app can have thousands.
List<String> importersOf(String root, List<String> files, {int max = 100}) {
  String plain(String path) => path.replaceAll(r'\', '/');
  final lib = Directory('$root/lib');
  if (!lib.existsSync()) return const [];
  final libUri = lib.absolute.uri;
  String? package;
  try {
    package = RegExp(
      r'^name:\s*(\w+)',
      multiLine: true,
    ).firstMatch(File('$root/pubspec.yaml').readAsStringSync())?.group(1);
  } on FileSystemException {
    // Relative imports still resolve.
  }

  // Who takes a file in, and whether it passes it on to its own importers.
  final uses = <String, List<({String path, bool passesOn})>>{};
  try {
    for (final file in lib.listSync(recursive: true, followLinks: false)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final text = file.readAsStringSync();
      for (final match in _directive.allMatches(text)) {
        final uri = match[2]!;
        final own = 'package:$package/';
        final target = uri.startsWith(own)
            ? libUri.resolve(uri.substring(own.length))
            : uri.contains(':')
            ? null
            : file.absolute.uri.resolve(uri);
        if (target == null) continue;
        (uses[plain(target.toFilePath())] ??= []).add((
          path: file.path,
          passesOn: match[1] != 'import',
        ));
      }
    }
  } on FileSystemException {
    // A file deleted during the scan: what was read still counts.
  }

  final edited = {for (final f in files) plain(File(f).absolute.path)};
  final reached = {...edited};
  final queue = [...edited];
  final found = <String>{};
  while (queue.isNotEmpty) {
    for (final user in uses[queue.removeLast()] ?? const []) {
      final path = plain(File(user.path).absolute.path);
      if (!edited.contains(path)) found.add(user.path);
      if (user.passesOn && reached.add(path)) queue.add(path);
    }
  }
  return found.take(max).toList();
}

/// Read-only syntax check for manual connections without compiler output.
/// File timestamps can predate the current isolate (e.g. restored files).
/// Check a bounded set even then. These diagnostics describe disk contents,
/// which may include files outside the running app's import graph.
Future<String> syntaxErrorsOnDisk(
  String root,
  DateTime since,
  Future<ProcessResult> Function(List<String>, {String? workingDirectory})
  runner,
) async {
  var files = dartFilesChangedSince(root, since);
  if (files.isEmpty) {
    files = dartFilesChangedSince(root, DateTime.fromMillisecondsSinceEpoch(0));
  }
  if (files.isEmpty) return '';
  try {
    final result = await runner([
      'dart',
      'format',
      '--output=none',
      '--show=none',
      ...files,
    ], workingDirectory: root).timeout(const Duration(seconds: 5));
    final pattern = RegExp(
      r'^line (\d+), column (\d+) of (.+?\.dart): (.+)$',
      multiLine: true,
    );
    final errors = <String>[];
    for (final match in pattern.allMatches(
      '${result.stderr}\n${result.stdout}',
    )) {
      final path = match[3]!.replaceAll(r'\', '/');
      final prefix = '${root.replaceAll(r'\', '/')}/';
      final relative = path.startsWith(prefix)
          ? path.substring(prefix.length)
          : path;
      errors.add('$relative:${match[1]}:${match[2]}: ${match[4]}');
      if (errors.length == 8) break;
    }
    return errors.join('\n');
  } catch (_) {
    return '';
  }
}

/// What hot_reload / hot restart tells the agent when flutter_tools fails:
/// the error without flutter_tools' own stack frames, and a hint for the
/// cause that can be told from the message.
///
/// [compileErrors] are the compiler's or analyzer's own lines, when they
/// could be found: flutter_tools prints them in its terminal and answers
/// the call with an empty message.
String reloadFailureText(
  String service,
  String details, {
  String compileErrors = '',
  String syntaxErrors = '',
}) {
  final message = details
      .split('\n')
      .where((line) => !_toolFrame.hasMatch(line))
      .where((line) => line.trim() != '<asynchronous suspension>')
      .join('\n')
      .trim();
  if (compileErrors.isNotEmpty) {
    return '$service failed: the code does not compile.\n$compileErrors\n'
        'Fix this and call hot_reload again; the app is still running the '
        'code from before.';
  }
  if (syntaxErrors.isNotEmpty) {
    return '$service failed. ${message.isEmpty ? "" : "$message\n"}'
        'Syntax errors on disk:\n$syntaxErrors\nFix these and retry hot_reload.';
  }
  if (message.isEmpty) {
    return '$service failed: Flutter returned no diagnostic. Check the '
        'flutter run or IDE console for the compiler output.\n${_hintFor(message)}';
  }
  return '$service failed: $message\n${_hintFor(message)}';
}

final _compilerError = RegExp(r'^\S+\.dart:\d+:\d+: Error: ');

/// The compiler errors in [output] (what `flutter run` printed during a
/// reload): each `file:line:col: Error: …` with the source lines under it.
/// At most [max] errors and [maxChars] characters.
String compileErrorsIn(String output, {int max = 8, int maxChars = 2000}) {
  final blocks = <List<String>>[];
  var inError = false;
  for (final line in output.split('\n')) {
    if (_compilerError.hasMatch(line)) {
      blocks.add([line.trimRight()]);
      inError = true;
    } else if (inError && line.startsWith(' ') && line.trim().isNotEmpty) {
      blocks.last.add(line.trimRight());
    } else {
      inError = false;
    }
  }
  // The same error is printed again on a retry.
  final unique = {for (final b in blocks) b.join('\n')}.toList();
  var text = unique.take(max).join('\n');
  if (unique.length > max) text += '\n… ${unique.length - max} more errors';
  return text.length > maxChars ? '${text.substring(0, maxChars)}…' : text;
}

/// The errors in `dart analyze --format=machine` [output], as
/// `path:line:col: message`, paths relative to [root] with forward slashes
/// (the analyzer prints them in the platform's own style, field test #341).
String analyzerErrorsIn(String output, String root, {int max = 8}) {
  final errors = <String>[];
  for (final line in output.split('\n')) {
    final parts = line.split('|');
    if (parts.length < 8 || parts[0] != 'ERROR') continue;
    // The machine format escapes a backslash with another.
    var path = parts[3].replaceAll(r'\\', '/').replaceAll(r'\', '/');
    final prefix = '${root.replaceAll(r'\', '/')}/';
    if (path.startsWith(prefix)) path = path.substring(prefix.length);
    errors.add('$path:${parts[4]}:${parts[5]}: ${parts.sublist(7).join('|')}');
  }
  final shown = errors.take(max).join('\n');
  return errors.length > max
      ? '$shown\n… ${errors.length - max} more errors'
      : shown;
}

/// The folder with the pubspec.yaml above [file], or null. [file] may come
/// from a `file:` URI and hold either separator (a Windows path walks up on
/// `\`, field test #342).
String? projectRootOfFile(String file, {bool Function(String)? exists}) {
  var dir = file.replaceAll(r'\', '/');
  while (true) {
    final cut = dir.lastIndexOf('/');
    if (cut <= 0) return null;
    dir = dir.substring(0, cut);
    if ((exists ?? _fileExists)('$dir/pubspec.yaml')) return dir;
  }
}

bool _fileExists(String path) => File(path).existsSync();

/// Dart files under [root]'s source folders changed after [since], newest
/// first, at most [max]: what a failed reload was about.
List<String> dartFilesChangedSince(
  String root,
  DateTime since, {
  int max = 20,
}) {
  final found = <({String path, DateTime at})>[];
  for (final name in const ['lib', 'tool', 'bin', 'test_driver']) {
    final dir = Directory('$root/$name');
    if (!dir.existsSync()) continue;
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final at = entity.lastModifiedSync();
        if (at.isAfter(since)) found.add((path: entity.path, at: at));
      }
    } catch (_) {}
  }
  found.sort((a, b) => b.at.compareTo(a.at));
  return [for (final f in found.take(max)) f.path];
}

/// A frame of flutter_tools' stack trace: `#12  HotRunner._updateDevFS (…)`.
final _toolFrame = RegExp(r'^\s*#\d+\s');

/// Whether [details] names no cause of its own, so the compiler's errors
/// are worth looking for.
bool mayBeCompileError(String details) =>
    _hintFor(details).startsWith('HINT: usually a compile error');

String _hintFor(String message) {
  // flutter_tools copies the compiled kernel straight into the app's temp
  // directory. For a sandboxed macOS app that is inside the app's container,
  // which macOS keeps other processes out of unless the one that ran
  // `flutter run` was allowed to manage apps.
  if (message.contains('/Library/Containers/') &&
      (message.contains('failed to create file') ||
          message.contains('Operation not permitted') ||
          message.contains('Permission denied') ||
          message.contains('FileSystemException'))) {
    // The old hint ended "relaunch after each edit", and agents did: 224
    // launch_app calls at ~38 s each against 111 hot reloads (field-test log).
    return 'HINT: not a compile error. macOS stopped `flutter run` from '
        'writing into this sandboxed app\'s container. Fix it once: in '
        'macos/Runner/DebugProfile.entitlements set '
        '<key>com.apple.security.app-sandbox</key><false/> (debug builds '
        'only; Release stays sandboxed; `fp init` does this), then '
        'launch_app(relaunch: true) once — hot reload works after that. To '
        'keep the sandbox instead, the user can allow the program that ran '
        '`flutter run` under System Settings > Privacy & Security > App '
        'Management (for launch_app on macOS: FlutterPilot, '
        '~/Library/Application Support/FlutterPilot/FlutterPilot.app).';
  }
  // An asset the build lists is gone (field test: SVGs deleted while the app
  // ran); the agent took "compile error" at its word, then rebuilt the app.
  if (message.contains('failed to copy') ||
      message.contains('Unable to load asset')) {
    return 'HINT: not a compile error. An asset the build expects is '
        'missing (deleted, moved or renamed). Restore the file or fix the '
        'assets: list in pubspec.yaml, then call hot_reload again; if it '
        'fails the same way, stop the app and run it again.';
  }
  return 'HINT: usually a compile error — run `dart analyze` on the edited '
      'files, fix, and retry. Some changes (main(), static initializers) '
      'need hot_reload(restart: true).';
}
