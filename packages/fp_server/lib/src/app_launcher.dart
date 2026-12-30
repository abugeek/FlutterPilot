/// Starting the app for `launch_app`: which command, where its output goes,
/// and how it keeps running after the MCP server that started it is gone.
///
/// Field sessions hand-rolled this each time (`pkill`, `nohup flutter run`,
/// a loop grepping the log for the VM service URI), and killed the app when
/// a hot restart would have done.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'fleet_manager.dart' show normalizeVmServiceUri;
import 'headless.dart';
import 'start_command.dart';
import 'vm_discovery.dart';

export 'start_command.dart' show killLaunchTree;

/// `flutter run`'s output, for a launch that fails or is still building.
const launchLogFile = '.dart_tool/flutterpilot_run.log';

/// The output of the launch before this one: a relaunch used to erase what
/// the app that was just stopped had printed (slow-frame warnings, in the
/// case that prompted this).
const previousLaunchLogFile = '.dart_tool/flutterpilot_run.prev.log';

/// The pid of the running launch command; gone when it has exited.
const launchPidFile = '.dart_tool/flutterpilot_run.pid';

/// A project's own way to start the app, checked in:
/// `{"command": ["./scripts/run_macos.sh", "-t", "tool/pilot_main.dart"]}`.
const launchConfigFile = 'flutterpilot/launch.json';

/// The name a launch's files carry for [device], so apps on several devices
/// run side by side, each with its own log, pid and URI file. Null (the
/// original names) when no device is named.
String? launchSlot(String? device) {
  final d = device?.trim();
  if (d == null || d.isEmpty || d == 'default') return null;
  return d.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
}

/// [file] (one of the launch files above, or the URI file) for the launch on
/// [device]: `flutterpilot_run.log` becomes `flutterpilot_run.<slot>.log`.
String launchFileFor(String file, String? device) {
  final slot = launchSlot(device);
  if (slot == null) return file;
  final base = file.lastIndexOf('/') + 1;
  final dot = file.indexOf('.', base);
  return dot < 0
      ? '$file.$slot'
      : '${file.substring(0, dot)}.$slot${file.substring(dot)}';
}

/// What the supervisor writes to the log when the command exits.
const _exitMarker = '[flutterpilot] launch command exited with code ';

/// The command that starts the app in [root].
class LaunchCommand {
  const LaunchCommand(
    this.command, {
    required this.fromConfig,
    this.takesDevice = false,
    this.label,
  });

  final List<String> command;

  /// From [launchConfigFile]: target and mode are the project's, and the
  /// device too unless [takesDevice].
  final bool fromConfig;

  /// The config's command has a `${device}` placeholder: the caller's device
  /// was put in.
  final bool takesDevice;

  /// What to call the command in messages, when its arguments say little.
  final String? label;

  @override
  String toString() => label ?? command.join(' ');
}

/// Whether [root] starts its app its own way ([launchConfigFile]): `target`
/// and `mode` are the project's then, and `device` too unless its command has
/// a `${device}` placeholder ([launchConfigTakesDevice]).
bool hasLaunchConfig(Directory root) =>
    File(p.join(root.path, launchConfigFile)).existsSync();

const _devicePlaceholder = r'${device}';

/// [launchConfigFile]'s `command` and optional default `device`. Throws a
/// [FormatException] naming what is wrong with the file.
({List<String> command, String? device}) _readLaunchConfig(Directory root) {
  final config = File(p.join(root.path, launchConfigFile));
  final Object? json;
  try {
    json = jsonDecode(config.readAsStringSync());
  } on FormatException catch (e) {
    throw FormatException('$launchConfigFile is not JSON: ${e.message}');
  }
  final command = json is Map ? json['command'] : null;
  if (command is! List ||
      command.isEmpty ||
      command.any((part) => part is! String || part.isEmpty)) {
    throw const FormatException(
      '$launchConfigFile needs "command": a list of strings, e.g. '
      '{"command": ["flutter", "run", "-d", "macos"]}',
    );
  }
  final device = (json as Map)['device'];
  if (device != null && (device is! String || device.trim().isEmpty)) {
    throw const FormatException(
      '$launchConfigFile "device" must be a device id, e.g. "macos".',
    );
  }
  return (command: command.cast<String>(), device: (device as String?)?.trim());
}

/// Whether [launchConfigFile]'s command takes the caller's `device` through a
/// `${device}` placeholder, so one config starts the app on any device.
bool launchConfigTakesDevice(Directory root) =>
    hasLaunchConfig(root) &&
    _readLaunchConfig(root).command.any((p) => p.contains(_devicePlaceholder));

/// [launchConfigFile]'s default `device`: the one a launch with no `device`
/// runs on (and the name its files and fleet entry carry).
String? launchConfigDevice(Directory root) =>
    hasLaunchConfig(root) ? _readLaunchConfig(root).device : null;

/// [launchConfigFile]'s command when the project has one (with [device], or
/// its default `device`, in place of `${device}`), else `flutter run` with
/// [device], [target] and [mode]. Throws a [FormatException] naming what is
/// wrong with the file.
LaunchCommand launchCommandFor(
  Directory root, {
  String? device,
  String? target,
  String? mode,
}) {
  if (isHeadless(device)) {
    if (mode == 'profile') {
      throw const FormatException('A headless run is a debug build only.');
    }
    if (hasLaunchConfig(root) && !launchConfigTakesDevice(root)) {
      throw const FormatException(
        '$launchConfigFile starts the app on its own device: put \${device} '
        'in its command to run it headless.',
      );
    }
    if (!hasLaunchConfig(root)) {
      final entry = writeHeadlessEntrypoint(root, target ?? 'lib/main.dart');
      return LaunchCommand(
        [headlessFlag, entry],
        fromConfig: false,
        label: device,
      );
    }
    final base = launchCommandFor(root, device: headlessFlutterDevice);
    final wrapped = headlessCommand(root, base.command);
    final defines = cachedHeadlessDefines(wrapped);
    if (defines != null) {
      return LaunchCommand(
        [headlessFlag, wrapped.last, ...defines],
        label: device,
        fromConfig: true,
        takesDevice: true,
      );
    }
    // A script or other build options: let the project do the build.
    return LaunchCommand(wrapped, fromConfig: true, takesDevice: true);
  }
  if (hasLaunchConfig(root)) {
    final config = _readLaunchConfig(root);
    final takesDevice = config.command.any(
      (part) => part.contains(_devicePlaceholder),
    );
    if (!takesDevice) {
      return LaunchCommand(config.command, fromConfig: true);
    }
    final asked = device == null || device.trim().isEmpty
        ? config.device
        : device.trim();
    if (asked == null) {
      throw const FormatException(
        '$launchConfigFile runs the app on \${device} and sets no default '
        '"device": pass device, e.g. launch_app(device: "macos").',
      );
    }
    return LaunchCommand(
      [
        for (final part in config.command)
          part.replaceAll(_devicePlaceholder, asked),
      ],
      fromConfig: true,
      takesDevice: true,
    );
  }
  return LaunchCommand([
    'flutter',
    'run',
    '--vmservice-out-file=${launchFileFor(VmDiscoveryService.uriFile, device)}',
    if (mode == 'profile') '--profile',
    if (device != null && device.isNotEmpty) ...['-d', device],
    ...browserFlagsFor(device),
    if (target != null && target.isNotEmpty) ...['-t', target],
  ], fromConfig: false);
}

/// What `flutter run` needs so that a web app goes on drawing while another
/// window covers the browser: Chrome stops its frames then, and with an
/// editor in front every tap took 1.4 s and showed nothing.
List<String> browserFlagsFor(String? device) =>
    const {'chrome', 'edge'}.contains(device?.toLowerCase())
    ? const [
        '--web-browser-flag=--disable-backgrounding-occluded-windows',
        '--web-browser-flag=--disable-features=CalculateNativeWinOcclusion',
      ]
    : const [];

/// The device a `launch_app` call is for, which also names its launch files
/// ([launchSlot]) and its fleet entry: the caller's [requested] device (unless
/// launch.json fixes the device: [hasConfig] without [takesDevice]), else
/// [runningName], the device a relaunch replaces, else launch.json's default
/// [configDevice]. Null leaves the choice to [prepareLaunch].
String? launchDevice({
  String? requested,
  required bool hasConfig,
  required bool takesDevice,
  String? configDevice,
  String? runningName,
}) {
  final asked = requested?.trim();
  return (hasConfig && !takesDevice || asked == null || asked.isEmpty
          ? null
          : asked) ??
      runningName ??
      configDevice;
}

/// The `-d` id of an app running on [operatingSystem], when the platform
/// names the device itself: a desktop app runs on the device called
/// `windows`, `macos` or `linux`. A web app's id is its browser and a phone's
/// is its serial, neither of which the platform gives: those are null, so the
/// caller lists the connected devices instead (field test #346).
String? deviceForPlatform(String? operatingSystem, {bool isWeb = false}) {
  if (isWeb) return null;
  return switch (operatingSystem) {
    'macos' || 'linux' || 'windows' => operatingSystem,
    _ => null,
  };
}

/// The ids `flutter devices --machine` lists, which is what `flutter run -d`
/// takes. Empty when the command fails or says nothing: the caller then lets
/// `flutter run` decide, as it did before.
Future<List<String>> flutterDeviceIds() async {
  try {
    final result = await runProgram(['flutter', 'devices', '--machine']);
    final decoded = jsonDecode('${result.stdout}');
    if (decoded is! List) return const [];
    return [
      for (final device in decoded)
        if (device is Map && device['id'] is String) '${device['id']}',
    ];
  } catch (_) {
    return const [];
  }
}

/// What `launch_app` will run and where, decided before the app it replaces
/// is stopped.
class LaunchPlan {
  const LaunchPlan.on(
    this.device,
    this.command, {
    this.deviceWasRunning = false,
  }) : refusal = null;

  /// Return [refusal] instead of launching: nothing was stopped or started.
  const LaunchPlan.refused(this.refusal)
    : device = null,
      command = null,
      deviceWasRunning = false;

  /// The `-d` value, or null to let `flutter run` pick the only connected
  /// device (as it did before).
  final String? device;

  /// The command that starts the app, already resolved.
  final LaunchCommand? command;

  /// The error to return in place of a launch.
  final String? refusal;

  /// Whether [device] came from the app being replaced, so the response can
  /// say so (field test #346).
  final bool deviceWasRunning;
}

/// Whether a `launch_app` call only waits for the launch a previous call
/// started: its command is still running, nothing is connected yet, and this
/// call is not a relaunch.
///
/// Such a call answers "Still building … call launch_app again to keep
/// waiting", so it has to work with no `device` on a machine with several
/// devices: nothing is chosen, `flutter devices` is not run and nothing is
/// stopped (review of PR #128). This is settled *before* the device question.
bool waitsForRunningLaunch({
  required bool relaunch,
  required bool launchRunning,
  required bool connected,
}) => !relaunch && launchRunning && !connected;

/// Works out where a launch will run and what will start it, and only then
/// stops the app a relaunch replaces.
///
/// The order is the point (field test #346): a relaunch with no `device` on a
/// machine with several devices stopped the app first and *then* let
/// `flutter run` refuse with "More than one device connected", leaving the
/// agent with no app at all. Everything knowable up front is settled first:
/// the device — the caller's, else the one the running app is on, else the
/// machine's only one, left to `flutter run` as before — then the command
/// ([commandFor]). When the device cannot be told, the plan is a [refusal]
/// naming the devices to pass and [stop] is not called.
///
/// A call that only waits for a launch already going on
/// ([waitsForRunningLaunch]) asks none of that: it plans nothing, lists
/// nothing and stops nothing, and only needs a command for its messages.
Future<LaunchPlan> prepareLaunch({
  required bool relaunch,

  /// The caller's own [waitsForRunningLaunch] answer: this call only waits.
  bool waitingForLaunch = false,
  required bool chooseDevice,
  String? requested,
  String? runningPlatform,
  bool runningIsWeb = false,
  required Future<List<String>> Function() listDevices,
  required LaunchCommand Function(String? device) commandFor,
  required Future<void> Function() stop,
}) async {
  final asked = requested?.trim();
  if (waitingForLaunch) {
    // The device the running launch used is not recorded, so the command for
    // the messages is this call's own, as it was before the ordering change.
    final device = !chooseDevice || asked == null || asked.isEmpty
        ? null
        : asked;
    return LaunchPlan.on(device, commandFor(device));
  }
  var device = !chooseDevice || asked == null || asked.isEmpty ? null : asked;
  var deviceWasRunning = false;
  if (chooseDevice && device == null) {
    device = deviceForPlatform(runningPlatform, isWeb: runningIsWeb);
    deviceWasRunning = device != null;
    if (device == null) {
      final devices = await listDevices();
      if (devices.length > 1) {
        return LaunchPlan.refused(
          'More than one device is connected (${devices.join(', ')}) and '
          'FlutterPilot cannot tell which one to use; nothing was launched or '
          'stopped. Pass device: launch_app(device: "${devices.first}").',
        );
      }
    }
  }
  final command = commandFor(device);
  if (relaunch) await stop();
  return LaunchPlan.on(device, command, deviceWasRunning: deviceWasRunning);
}

/// Flutter apps under [roots] (a pubspec.yaml that depends on the Flutter
/// SDK and has a lib/main.dart or a launch config), nearest first.
List<Directory> flutterAppsUnder(List<Directory> roots, {int maxDepth = 3}) {
  final found = <String>{};
  void scan(Directory dir, int depth) {
    if (_isFlutterApp(dir)) {
      found.add(p.normalize(dir.absolute.path));
      return;
    }
    if (depth >= maxDepth) return;
    List<FileSystemEntity> children;
    try {
      children = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final child in children) {
      final name = p.basename(child.path);
      if (child is Directory &&
          !name.startsWith('.') &&
          name != 'build' &&
          name != 'node_modules') {
        scan(child, depth + 1);
      }
    }
  }

  for (final root in roots) {
    if (root.existsSync()) scan(root, 0);
  }
  return [for (final path in found) Directory(path)];
}

bool _isFlutterApp(Directory dir) {
  final pubspec = File(p.join(dir.path, 'pubspec.yaml'));
  if (!pubspec.existsSync()) return false;
  if (File(p.join(dir.path, launchConfigFile)).existsSync()) return true;
  try {
    return RegExp(
          r'^\s+sdk:\s*flutter\s*$',
          multiLine: true,
        ).hasMatch(pubspec.readAsStringSync()) &&
        File(p.join(dir.path, 'lib', 'main.dart')).existsSync();
  } catch (_) {
    return false;
  }
}

/// Read-only. Discovery can miss a build in progress, and launch.json
/// can execute a script. Never start an app as a side effect of a read.
String nextLaunch(List<Directory> roots) {
  final apps = flutterAppsUnder(roots);
  if (apps.length != 1) return VmDiscoveryService.howToStart;
  final root = apps.single;
  try {
    if (runningLaunchLogs(root).isNotEmpty) {
      return 'A launch is in progress or still running. Retry get_app_summary after the first frame.';
    }
    final custom = hasLaunchConfig(root);
    if (custom && !launchConfigTakesDevice(root)) {
      return 'Call launch_app() to use $launchConfigFile on its configured device. Headless needs a \${device} placeholder and fp_sdk.';
    }
    // Check resolution and SDK support without writing a wrapper.
    headlessEntrypoint(root, 'lib/main.dart');
    return 'Next: launch_app(device: "headless")${custom ? " using $launchConfigFile" : ""}, then get_app_summary(). '
        'If already starting, wait for the first frame instead.';
  } on FormatException catch (e) {
    if (e.message.contains('fp init')) {
      return 'Without fp_sdk, use flutter run then get_app_summary() for inspection only. '
          'For headless, taps and checks, run fp init in the app first.';
    }
    return e.message;
  } on FileSystemException {
    return VmDiscoveryService.howToStart;
  }
}

final _vmServiceUri = RegExp(
  r'(?:Dart VM Service|Debug service)[^\n]*?((?:http|ws)://(?:127\.0\.0\.1|localhost|\[::1\]):\d+/[^\s]*)',
);

/// The VM service URI `flutter run` printed in [log], if it got that far.
String? vmServiceUriIn(String log) => _vmServiceUri.firstMatch(log)?.group(1);

/// The exit code of the launch command, once [log] records it.
int? launchExitCodeIn(String log) {
  final at = log.lastIndexOf(_exitMarker);
  if (at < 0) return null;
  return int.tryParse(
    log.substring(at + _exitMarker.length).split('\n').first.trim(),
  );
}

/// The end of [log] an agent needs to see why a launch failed: the last
/// [lines] non-empty lines, without the supervisor's own marker.
String launchLogTail(String log, {int lines = 30, int maxChars = 3000}) {
  final kept = log
      .split('\n')
      .map((line) => line.trimRight())
      .where((line) => line.isNotEmpty && !line.startsWith(_exitMarker))
      .toList();
  var tail = kept
      .skip(kept.length > lines ? kept.length - lines : 0)
      .join('\n');
  if (tail.length > maxChars) {
    tail = '…${tail.substring(tail.length - maxChars)}';
  }
  return tail;
}

/// The pid in [root]'s [launchPidFile] (for the launch on [device]) if that
/// process is still running.
int? runningLaunchPid(Directory root, {String? device}) {
  final file = File(p.join(root.path, launchFileFor(launchPidFile, device)));
  try {
    if (!file.existsSync()) return null;
    // Read and probe the same inode. A relaunch can replace the pid file
    // between two opens, making the new lock appear to confirm the old pid.
    final probe = file.openSync();
    try {
      final text = utf8.decode(probe.readSync(64), allowMalformed: true).trim();
      final locked = text.startsWith('locked ');
      final child = int.tryParse(locked ? text.substring(7) : text);
      if (child == null || child <= 0) return null;
      // Windows and supervisors started by older servers use plain pids.
      if (!locked) return child == pid || _isRunning(child) ? child : null;
      // A sandbox can deny kill -0 even for our own launch. A stale file
      // (even a reused pid) has no supervisor holding the lock.
      try {
        probe.lockSync(FileLock.shared);
        return null;
      } on FileSystemException catch (e) {
        // F_SETLK reports EACCES or EAGAIN for a conflicting lock.
        return const {13, 11, 35}.contains(e.osError?.errorCode) ? child : null;
      }
    } finally {
      probe.closeSync();
    }
  } on FileSystemException {
    return null; // Exited while checking.
  }
}

final _launchPidPattern = RegExp(r'^flutterpilot_run(?:\.(.+))?\.pid$');

/// The connected VM identifies its log even when a new server has no
/// permission to signal the launcher (kill -0). Check the startup banner
/// only: a long-running app may have printed megabytes since then.
List<File> reloadLogs(Directory root, {required String uri, String? device}) {
  final target = normalizeVmServiceUri(uri);
  if (target == null) return runningLaunchLogs(root, device: device);
  File? own;
  try {
    for (final pid in Directory(p.join(root.path, '.dart_tool')).listSync()) {
      final match = _launchPidPattern.firstMatch(p.basename(pid.path));
      if (match == null || pid is! File) continue;
      final log = File(
        p.join(root.path, launchFileFor(launchLogFile, match[1])),
      );
      try {
        final file = log.openSync();
        final String? address;
        try {
          address = vmServiceUriIn(
            utf8.decode(file.readSync(65536), allowMalformed: true),
          );
        } finally {
          file.closeSync();
        }
        if (address == null) {
          if (match[1] == launchSlot(device)) own = log;
        } else if (normalizeVmServiceUri(address) == target) {
          return [log];
        }
      } on FileSystemException {
        // This launch ended, or has not written its log yet.
      }
    }
  } on FileSystemException {
    return const [];
  }
  // Custom runners and very long builds may lack a recognizable banner.
  // Never substitute another slot's build output for the connected VM.
  return own != null && runningLaunchPid(root, device: device) != null
      ? [own]
      : const [];
}

/// The logs of the launches in [root] that still run: the one on [device],
/// else all of them. A server that did not launch the app (a new agent
/// session, `fp check`) knows its device only as `default`.
List<File> runningLaunchLogs(Directory root, {String? device}) {
  File log(String? slot) =>
      File(p.join(root.path, launchFileFor(launchLogFile, slot)));
  if (device != null && runningLaunchPid(root, device: device) != null) {
    if (log(device) case final own when own.existsSync()) return [own];
  }
  try {
    return [
      for (final file in Directory(
        p.join(root.path, '.dart_tool'),
      ).listSync().whereType<File>())
        if (_launchPidPattern.firstMatch(p.basename(file.path))
            case final match?)
          if (runningLaunchPid(root, device: match[1]) != null)
            if (log(match[1]) case final own when own.existsSync()) own,
    ];
  } on FileSystemException {
    return const [];
  }
}

/// The headless runs going on in [root] and where each answers, from their own
/// logs: the platform is the same for all, so it cannot tell them apart.
Map<String, String> runningHeadless(Directory root) => {
  for (final log in runningLaunchLogs(root))
    if (RegExp(
          r'^flutterpilot_run\.(.+)\.log$',
        ).firstMatch(p.basename(log.path))?.group(1)
        case final name? when isHeadless(name))
      name: ?vmServiceUriIn(log.readAsStringSync()),
};

final _winKernel32 = Platform.isWindows ? _WinKernel32() : null;

class _WinKernel32 {
  static final _dll = DynamicLibrary.open('kernel32.dll');
  final openProcess = _dll
      .lookupFunction<
        IntPtr Function(Uint32, Int32, Uint32),
        int Function(int, int, int)
      >('OpenProcess');
  final getExitCodeProcess = _dll
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint32>),
        int Function(int, Pointer<Uint32>)
      >('GetExitCodeProcess');
  final closeHandle = _dll
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

  /// Checks whether [pid] is alive via Win32 FFI (<0.05ms vs ~250ms for
  /// spawning `tasklist.exe`).
  bool isRunning(int pid) {
    if (pid <= 0) return false;
    // PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
    final handle = openProcess(0x1000, 0, pid);
    if (handle == 0) return false;
    try {
      return using((arena) {
        final code = arena<Uint32>();
        // STILL_ACTIVE = 259
        return getExitCodeProcess(handle, code) != 0 && code.value == 259;
      });
    } finally {
      closeHandle(handle);
    }
  }
}

bool _isRunning(int pid) {
  try {
    if (Platform.isWindows) {
      final k = _winKernel32;
      if (k != null) return k.isRunning(pid);
      final r = Process.runSync('tasklist', ['/FI', 'PID eq $pid', '/NH']);
      return '${r.stdout}'.contains(' $pid ');
    }
    return Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

bool get _compiled =>
    !p.basenameWithoutExtension(Platform.resolvedExecutable).startsWith('dart');

/// Starts [command] in [root] under a supervisor (this same executable with
/// `--supervise`) that is detached from the MCP server: the app keeps
/// running when the agent's session ends, and the next one finds it.
/// No shell is involved; the output goes to [launchLogFile] (the one for
/// [device]: each device's launch has its own files).
///
/// On macOS the supervisor runs as [macLauncherApp], opened through
/// LaunchServices, when that works; otherwise it is started directly.
Future<void> startSupervised(
  Directory root,
  List<String> command, {
  Map<String, String>? environment,
  String? device,
}) async {
  // The old launch may still be draining its log after the app exits.
  if (runningLaunchPid(root, device: device) != null) {
    throw ProcessException(
      command.first,
      const [],
      'The previous launcher is still running.',
    );
  }
  startLaunchLog(root, device: device);
  final slot = launchSlot(device);
  final exe = Platform.resolvedExecutable;
  final compiled = _compiled;
  if (Platform.isMacOS && compiled) {
    final app = await macLauncherApp(exe);
    if (app != null) {
      final env = {...Platform.environment, ...?environment};
      final opened = await Process.run('open', [
        '-n',
        '-g',
        app,
        for (final e in env.entries) ...['--env', '${e.key}=${e.value}'],
        '--args',
        superviseFlag,
        if (slot != null) '$_slotFlag$slot',
        root.absolute.path,
        ...command,
      ]);
      if (opened.exitCode == 0) return;
    }
  }
  await Process.start(
    exe,
    [
      if (!compiled) Platform.script.toFilePath(),
      superviseFlag,
      if (slot != null) '$_slotFlag$slot',
      root.absolute.path,
      ...command,
    ],
    workingDirectory: root.path,
    environment: environment,
    mode: ProcessStartMode.detached,
  );
}

/// The macOS app bundle the supervisor runs as, so macOS has a real app to ask
/// for camera, microphone and other privacy permissions.
///
/// macOS charges a process's privacy requests to its *responsible* process:
/// whatever started the chain. `flutter run` starts the app as its own child,
/// so an app launched from the MCP server answered to the agent's command-line
/// server, which cannot show a prompt, and every camera request was denied
/// without one (e.g. camera prompts like "Scan customer card"). Opened through LaunchServices,
/// this bundle is the responsible process of `flutter run` and of the app
/// under it: macOS asks once for "FlutterPilot", like it would for Terminal,
/// and the user can allow it under App Management for hot reload into a
/// sandboxed app's container.
///
/// The bundle is [exe] with an Info.plist, ad-hoc signed, under
/// [supportDir] (default `~/Library/Application Support/FlutterPilot`), and is
/// refreshed when [exe] changes. Null when it cannot be made: the caller then
/// starts the supervisor directly.
Future<String?> macLauncherApp(String exe, {String? supportDir}) async {
  try {
    final dir =
        supportDir ??
        p.join(
          Platform.environment['HOME']!,
          'Library',
          'Application Support',
          'FlutterPilot',
        );
    final app = p.join(dir, 'FlutterPilot.app');
    final source = File(exe);
    final bin = File(p.join(app, 'Contents', 'MacOS', 'fp_server'));
    // Signing rewrites the copy, so which build it is lives beside the bundle
    // (inside, it would break the signature).
    final stamp = File('$app.stamp');
    final stat = source.statSync();
    final id = '$exe ${stat.size} ${stat.modified.toIso8601String()}';
    if (bin.existsSync() &&
        stamp.existsSync() &&
        stamp.readAsStringSync() == id) {
      return app;
    }
    bin.parent.createSync(recursive: true);
    source.copySync(bin.path);
    File(
      p.join(app, 'Contents', 'Info.plist'),
    ).writeAsStringSync(_launcherInfoPlist);
    final sign = await Process.run('codesign', ['--force', '-s', '-', app]);
    if (sign.exitCode != 0) return null;
    stamp.writeAsStringSync(id);
    return app;
  } catch (_) {
    return null;
  }
}

const _launcherInfoPlist = '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>dev.flutterpilot.launcher</string>
	<key>CFBundleName</key><string>FlutterPilot</string>
	<key>CFBundleExecutable</key><string>fp_server</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>LSUIElement</key><true/>
	<key>NSCameraUsageDescription</key><string>Apps FlutterPilot launches for testing can use the camera.</string>
	<key>NSMicrophoneUsageDescription</key><string>Apps FlutterPilot launches for testing can use the microphone.</string>
	<key>NSLocationUsageDescription</key><string>Apps FlutterPilot launches for testing can use your location.</string>
	<key>NSBluetoothAlwaysUsageDescription</key><string>Apps FlutterPilot launches for testing can use Bluetooth.</string>
</dict>
</plist>
''';

/// Empties [launchLogFile] for a new launch, keeping what the last one
/// wrote as [previousLaunchLogFile].
void startLaunchLog(Directory root, {String? device}) {
  final log = File(p.join(root.path, launchFileFor(launchLogFile, device)));
  log.parent.createSync(recursive: true);
  try {
    if (log.existsSync() && log.lengthSync() > 0) {
      log.renameSync(
        p.join(root.path, launchFileFor(previousLaunchLogFile, device)),
      );
    }
  } catch (_) {
    // Losing the old output must not stop the new launch.
  }
  log.writeAsStringSync('');
}

/// First argument of the supervisor invocation; see [superviseLaunch].
const superviseFlag = '--supervise';

/// Optional argument before the folder: whose launch files ([launchSlot]).
const _slotFlag = '--slot=';

/// The supervisor: runs `args[1..]` in the folder `args[0]` (after an
/// optional `--slot=<slot>`), copies its output to [launchLogFile], keeps its
/// pid in [launchPidFile] while it runs, and records the exit code. Returns
/// that code.
Future<int> superviseLaunch(List<String> args) async {
  String? slot;
  if (args.isNotEmpty && args.first.startsWith(_slotFlag)) {
    slot = args.first.substring(_slotFlag.length);
    args = args.sublist(1);
  }
  if (args.length < 2) return 64;
  final root = Directory(args.first);
  final log = File(p.join(root.path, launchFileFor(launchLogFile, slot)));
  final pidFile = File(p.join(root.path, launchFileFor(launchPidFile, slot)));
  log.parent.createSync(recursive: true);
  // Keep the lock until all output (including the exit marker) is flushed.
  final lease = Platform.isWindows
      ? null
      : pidFile.openSync(mode: FileMode.append);
  try {
    lease?.lockSync();
  } on FileSystemException {
    // A competing supervisor owns this slot and its log.
    lease?.closeSync();
    return 1;
  }
  final sink = log.openWrite(mode: FileMode.append);
  void recordPid(int child) {
    if (lease == null) {
      pidFile.writeAsStringSync('$child');
    } else {
      lease
        ..truncateSync(0)
        ..writeStringSync('locked $child');
    }
  }

  int code;
  Directory? temp;
  try {
    if (isHeadless(slot)) {
      temp = Directory.systemTemp.createTempSync('fp_tester.');
    }
    // A killed shell can leave its DevFS kernels in the system temp folder.
    final environment = temp == null
        ? null
        : {
            for (final key in ['TMPDIR', 'TEMP', 'TMP']) key: temp.path,
          };
    if (args[1] == headlessFlag && environment != null) {
      // The supervisor is already detached. Starting another copy of the
      // server here costs an entire Dart startup and compilation in a checkout.
      recordPid(pid);
      try {
        code = await runHeadlessApp(
          root,
          slot!,
          args[2],
          args.sublist(3),
          sink,
          environment,
        );
      } catch (e) {
        sink.writeln('Headless launch failed: $e');
        code = 1;
      }
    } else {
      final process = await startProgram(
        args.sublist(1),
        workingDirectory: root.path,
        environment: environment,
      );
      recordPid(process.pid);
      await Future.wait([
        process.stdout.forEach(sink.add),
        process.stderr.forEach(sink.add),
      ]);
      code = await process.exitCode;
    }
  } on ProcessException catch (e) {
    sink.writeln('Could not start "${args[1]}": ${e.message}');
    if (Platform.isWindows && args[1].endsWith('.sh')) {
      sink.writeln(
        'It is a shell script: install Git for Windows (its bash runs it), '
        'or name a .bat in flutterpilot/launch.json.',
      );
    }
    code = 127;
  } finally {
    if (temp != null) {
      try {
        try {
          if (args[1] != headlessFlag) cleanTesterBuild(root, temp);
        } finally {
          temp.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // A failed cleanup must not hide the command's exit status.
      }
    }
  }
  sink.writeln('\n$_exitMarker$code');
  await sink.flush();
  await sink.close();
  try {
    pidFile.deleteSync();
  } catch (_) {}
  lease?.closeSync();
  return code;
}

/// Where a running launch is, from the end of [log] (what `flutter run`
/// printed so far): the agent otherwise waits blind for minutes.
String? launchPhase(String log) {
  const stages = <(String, String)>[
    ('Resolving dependencies', 'fetching packages'),
    ('pod install', 'installing iOS pods'),
    (
      'Running Gradle task',
      'compiling the Android app (Gradle: slow the first time)',
    ),
    (
      'Running Xcode build',
      'compiling the iOS app (Xcode: slow the first time)',
    ),
    ('Xcode build done', 'built; installing on the device'),
    ('Built build/', 'built; installing on the device'),
    ('Installing', 'installing on the device'),
    ('Syncing files to device', 'starting; waiting for the first frame'),
    ('Waiting for', 'waiting for the device (is it unlocked and connected?)'),
  ];
  var best = -1;
  String? phase;
  for (final (marker, text) in stages) {
    final at = log.lastIndexOf(marker);
    if (at > best) {
      best = at;
      phase = text;
    }
  }
  return phase;
}
