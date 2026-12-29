import 'dart:io';

import 'package:fp_server/fp_server.dart';
import 'package:fp_server/src/app_launcher.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fp_launch_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Directory app(String path, {bool main = true}) {
    final dir = Directory('${tmp.path}/$path')..createSync(recursive: true);
    File('${dir.path}/pubspec.yaml').writeAsStringSync(
      'name: a\ndependencies:\n  flutter:\n    sdk: flutter\n',
    );
    if (main) {
      File('${dir.path}/lib/main.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}');
    }
    return dir;
  }

  test('a relaunch never signals a replacement in the same slot', () async {
    final root = app('sample');
    final file = File(
      p.join(root.path, launchFileFor(launchPidFile, 'review-slot')),
    )..createSync(recursive: true);
    File(p.join(root.path, launchConfigFile))
      ..createSync(recursive: true)
      ..writeAsStringSync(r'{"command":["/usr/bin/false","${device}"]}');
    // Hold both locks through teardown. Even on a regression the only
    // signal target is a disposable child and no build can start.
    final helper = File(p.join(tmp.path, 'hold.dart'))
      ..writeAsStringSync(r'''
import 'dart:io';
void main(List<String> args) {
  final locks = <RandomAccessFile>[];
  for (final entry in {args.first:'$pid', '${args.first}.next':args.last}.entries) {
    locks.add(File(entry.key).openSync(mode:FileMode.write)
      ..lockSync()
      ..writeStringSync('locked ${entry.value}'));
  }
  stdout.writeln('ready');
  stdin.readLineSync();
  for(final lock in locks) {lock.closeSync();}
}
''');
    final next = await Process.start('/bin/sleep', ['30']);
    addTearDown(() async {
      next.kill();
      await next.exitCode;
    });
    final holder = await Process.start(Platform.resolvedExecutable, [
      helper.path,
      file.path,
      '${next.pid}',
    ]);
    addTearDown(() async {
      await holder.stdin.close();
      await holder.exitCode;
    });
    await holder.stdout.first;
    final server = FlutterPilotServer(
      projectRoot: root,
      staticTools: true,
      callLog: false,
    );
    addTearDown(server.stop);
    final call = server.callToolForTest('launch_app', {
      'device': 'review-slot',
      'relaunch': true,
    });
    await Future<void>.delayed(const Duration(milliseconds: 100));
    File('${file.path}.next').renameSync(file.path);
    final result = await call;
    expect(result.isError, true);
    expect(result.content.first.toJson()['text'], contains('Launcher changed'));
    expect(next.kill(), true);
  }, skip: Platform.isWindows);

  group('launchCommandFor', () {
    test('flutter run with the URI file, device, target and mode', () {
      final command = launchCommandFor(
        app('a'),
        device: 'macos',
        target: 'lib/dev.dart',
        mode: 'profile',
      );
      expect(command.fromConfig, isFalse);
      expect(command.command, [
        'flutter',
        'run',
        // Each device's launch has its own URI file.
        '--vmservice-out-file=.dart_tool/flutterpilot_vm_uri.macos',
        '--profile',
        '-d',
        'macos',
        '-t',
        'lib/dev.dart',
      ]);
    });

    test("the project's own command wins", () {
      final dir = app('a');
      File('${dir.path}/flutterpilot/launch.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"command": ["./scripts/run_macos.sh", "-t", "tool/pilot_main.dart"]}',
        );
      final command = launchCommandFor(dir, device: 'chrome');
      expect(command.fromConfig, isTrue);
      expect('$command', './scripts/run_macos.sh -t tool/pilot_main.dart');
    });

    test('a launch.json without a command list says what it needs', () {
      final dir = app('a');
      final file = File('${dir.path}/flutterpilot/launch.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"command": "flutter run"}');
      expect(
        () => launchCommandFor(dir),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('a list of strings'),
          ),
        ),
      );
      file.writeAsStringSync('{nope');
      expect(() => launchCommandFor(dir), throwsFormatException);
    });
  });

  group('several devices', () {
    test('each device has its own launch files; no device keeps the names', () {
      expect(launchFileFor(launchLogFile, null), launchLogFile);
      expect(launchFileFor(launchLogFile, 'default'), launchLogFile);
      expect(
        launchFileFor(launchLogFile, 'macos'),
        '.dart_tool/flutterpilot_run.macos.log',
      );
      expect(
        launchFileFor(previousLaunchLogFile, 'emulator-5554'),
        '.dart_tool/flutterpilot_run.emulator-5554.prev.log',
      );
      expect(
        launchFileFor(launchPidFile, 'iPhone 18 Pro (E2E)'),
        '.dart_tool/flutterpilot_run.iPhone_18_Pro_E2E_.pid',
      );
      expect(
        launchFileFor('.dart_tool/flutterpilot_vm_uri', 'macos'),
        '.dart_tool/flutterpilot_vm_uri.macos',
      );
    });

    test('a covered browser window goes on drawing', () {
      bool keepsDrawing(String device) => launchCommandFor(
        app('a'),
        device: device,
      ).command.any((a) => a.contains('occluded-windows'));
      expect(keepsDrawing('chrome'), isTrue);
      expect(keepsDrawing('windows'), isFalse);
    });

    test('flutter run writes the URI file of its device', () {
      expect(
        launchCommandFor(app('a'), device: 'emulator-5554').command,
        contains(
          '--vmservice-out-file=.dart_tool/flutterpilot_vm_uri.emulator-5554',
        ),
      );
    });

    File config(Directory dir, String json) =>
        File('${dir.path}/flutterpilot/launch.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(json);

    test(r'launch.json takes the device through ${device}', () {
      final dir = app('a');
      config(
        dir,
        r'{"command": ["./run.sh", "-d", "${device}"], "device": "macos"}',
      );
      expect(launchConfigTakesDevice(dir), isTrue);
      expect(launchConfigDevice(dir), 'macos');
      final command = launchCommandFor(dir, device: 'emulator-5554');
      expect(command.takesDevice, isTrue);
      expect('$command', './run.sh -d emulator-5554');
      // No device: the config's default.
      expect('${launchCommandFor(dir)}', './run.sh -d macos');
    });

    test(r'${device} with no default and no device says what to pass', () {
      final dir = app('a');
      config(dir, r'{"command": ["./run.sh", "${device}"]}');
      expect(
        () => launchCommandFor(dir),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('pass device'),
          ),
        ),
      );
    });

    test(r'a launch.json without ${device} keeps its own device', () {
      final dir = app('a');
      config(dir, '{"command": ["./run_macos.sh"]}');
      expect(launchConfigTakesDevice(dir), isFalse);
      expect('${launchCommandFor(dir, device: 'chrome')}', './run_macos.sh');
    });

    test('a bad default device is refused', () {
      final dir = app('a');
      config(dir, '{"command": ["./run.sh"], "device": 3}');
      expect(() => launchConfigDevice(dir), throwsFormatException);
    });

    test('which device a launch is for', () {
      // The caller's, when the command takes it.
      expect(
        launchDevice(
          requested: ' ios ',
          hasConfig: true,
          takesDevice: true,
          configDevice: 'macos',
        ),
        'ios',
      );
      expect(
        launchDevice(requested: 'ios', hasConfig: false, takesDevice: false),
        'ios',
      );
      // Not when launch.json fixes it: its default names the files.
      expect(
        launchDevice(
          requested: 'ios',
          hasConfig: true,
          takesDevice: false,
          configDevice: 'macos',
        ),
        'macos',
      );
      // A relaunch with none keeps the device it replaces, before the default.
      expect(
        launchDevice(
          hasConfig: true,
          takesDevice: true,
          configDevice: 'macos',
          runningName: 'emulator-5554',
        ),
        'emulator-5554',
      );
      expect(
        launchDevice(
          requested: '',
          hasConfig: true,
          takesDevice: true,
          configDevice: 'macos',
        ),
        'macos',
      );
      expect(launchDevice(hasConfig: false, takesDevice: false), isNull);
    });

    test('a device\'s launch has its own log and pid', () async {
      final code = await superviseLaunch([
        '--slot=emulator-5554',
        tmp.path,
        Platform.resolvedExecutable,
        '--version',
      ]);
      expect(code, 0);
      final log = File(
        '${tmp.path}/${launchFileFor(launchLogFile, 'emulator-5554')}',
      ).readAsStringSync();
      expect(log, contains('Dart SDK version'));
      expect(File('${tmp.path}/$launchLogFile').existsSync(), isFalse);
    });

    test('a stale supervisor file cannot identify a reused pid', () {
      File('${tmp.path}/$launchPidFile')
        ..createSync(recursive: true)
        ..writeAsStringSync('locked $pid');
      expect(runningLaunchPid(tmp), isNull);
    }, skip: Platform.isWindows);

    test('late exit output cannot enter the next launch log', () {
      final file = File('${tmp.path}/$launchLogFile')
        ..createSync(recursive: true);
      final writer = file.openSync(mode: FileMode.append);
      try {
        writer.writeStringSync('old');
        startLaunchLog(tmp);
        writer.writeStringSync(' exited');
      } finally {
        writer.closeSync();
      }
      expect(file.readAsStringSync(), isEmpty);
      expect(
        File('${tmp.path}/$previousLaunchLogFile').readAsStringSync(),
        'old exited',
      );
    }, skip: Platform.isWindows);

    test('a locked pid is live even without kill -0 access', () async {
      final file = File('${tmp.path}/$launchPidFile')
        ..createSync(recursive: true);
      final helper = File('${tmp.path}/hold.dart')
        ..writeAsStringSync(r'''
import 'dart:io';
void main(List<String> args) {
  final lock=File(args.single).openSync(mode:FileMode.write);
  lock.lockSync();
  lock.writeStringSync('locked 2147483647');
  stdout.writeln('ready');
  stdin.readLineSync();
  lock.closeSync();
}
''');
      final other = await Process.start(Platform.resolvedExecutable, [
        helper.path,
        file.path,
      ]);
      try {
        await other.stdout.first;
        expect(runningLaunchPid(tmp), 2147483647);
      } finally {
        await other.stdin.close();
        await other.exitCode;
      }
      expect(runningLaunchPid(tmp), isNull);
    }, skip: Platform.isWindows);

    test('a running launch is found per device', () {
      File('${tmp.path}/${launchFileFor(launchPidFile, 'ios')}')
        ..createSync(recursive: true)
        ..writeAsStringSync('$pid');
      expect(runningLaunchPid(tmp, device: 'ios'), pid);
      expect(runningLaunchPid(tmp, device: 'macos'), isNull);
      expect(runningLaunchPid(tmp), isNull);
      // Field case: another session than the one that launched the app knows
      // its device as `default`, and took 30 s to miss what this log says.
      List<String> logs(String? device) => [
        for (final f in runningLaunchLogs(tmp, device: device))
          f.path.replaceAll(r'\', '/').split('/').last,
      ];
      expect(logs('default'), isEmpty);
      for (final slot in ['ios', 'macos']) {
        File(
          '${tmp.path}/.dart_tool/flutterpilot_run.$slot.log',
        ).writeAsStringSync('');
      }
      expect(logs('default'), ['flutterpilot_run.ios.log']);
      expect(logs('ios'), ['flutterpilot_run.ios.log']);
    });

    test('reload chooses the connected VM even without a usable pid', () {
      File launch(String device, int port, String process) {
        File('${tmp.path}/${launchFileFor(launchPidFile, device)}')
          ..createSync(recursive: true)
          ..writeAsStringSync(process);
        return File(
          '${tmp.path}/${launchFileFor(launchLogFile, device)}',
        )..writeAsStringSync(
          'A Dart VM Service on x is available at: http://127.0.0.1:$port/key=/',
        );
      }

      launch('headless', 1, '$pid');
      final own = launch('headless-2', 2, 'unavailable');
      expect(
        p.normalize(
          reloadLogs(tmp, uri: 'ws://127.0.0.1:2/key=/ws').single.path,
        ),
        p.normalize(own.path),
      );
      expect(reloadLogs(tmp, uri: 'ws://127.0.0.1:1/other=/ws'), isEmpty);
    });

    test('a missing banner cannot pick a different live launch log', () {
      File('${tmp.path}/${launchFileFor(launchPidFile, 'headless-2')}')
        ..createSync(recursive: true)
        ..writeAsStringSync('$pid');
      final log = File(
        '${tmp.path}/${launchFileFor(launchLogFile, 'headless-2')}',
      )..writeAsStringSync('still building');
      const uri = 'ws://127.0.0.1:2/key=/ws';
      expect(reloadLogs(tmp, uri: uri, device: 'headless'), isEmpty);
      expect(
        p.normalize(
          reloadLogs(tmp, uri: uri, device: 'headless-2').single.path,
        ),
        p.normalize(log.path),
      );
    });

    test('headless runs are told apart by their own logs', () {
      for (final (name, uri) in [
        ('headless', 'http://127.0.0.1:1/a=/'),
        ('headless-2', 'http://127.0.0.1:2/b=/'),
        ('macos', 'http://127.0.0.1:3/c=/'),
        ('default', 'http://127.0.0.1:4/d=/'),
      ]) {
        File('${tmp.path}/${launchFileFor(launchLogFile, name)}')
          ..createSync(recursive: true)
          ..writeAsStringSync('A Dart VM Service on x is available at: $uri');
        File(
          '${tmp.path}/${launchFileFor(launchPidFile, name)}',
        ).writeAsStringSync('$pid');
      }
      expect(runningHeadless(tmp), {
        'headless': 'http://127.0.0.1:1/a=/',
        'headless-2': 'http://127.0.0.1:2/b=/',
      });
    });

    test('a new log keeps the previous one per device', () {
      File('${tmp.path}/${launchFileFor(launchLogFile, 'ios')}')
        ..createSync(recursive: true)
        ..writeAsStringSync('old');
      startLaunchLog(tmp, device: 'ios');
      expect(
        File(
          '${tmp.path}/${launchFileFor(previousLaunchLogFile, 'ios')}',
        ).readAsStringSync(),
        'old',
      );
      expect(File('${tmp.path}/$previousLaunchLogFile').existsSync(), isFalse);
    });
  });

  group('prepareLaunch', () {
    LaunchCommand flutterRun(String? device) => LaunchCommand([
      'flutter',
      'run',
      if (device != null) ...['-d', device],
    ], fromConfig: false);

    test('a relaunch keeps the device the running app is on', () async {
      final stopped = <String>[];
      final plan = await prepareLaunch(
        relaunch: true,
        chooseDevice: true,
        runningPlatform: 'windows',
        // The running app names its device, so nothing is listed (field
        // test #346).
        listDevices: () async => throw StateError('no listing needed'),
        commandFor: flutterRun,
        stop: () async => stopped.add('stopped'),
      );
      expect(plan.refusal, isNull);
      expect(plan.device, 'windows');
      expect(plan.deviceWasRunning, isTrue);
      expect('${plan.command}', 'flutter run -d windows');
      expect(stopped, ['stopped'], reason: 'the app it replaces is stopped');
    });

    test('the device the caller asked for wins over the running one', () async {
      var stopped = false;
      final plan = await prepareLaunch(
        relaunch: true,
        chooseDevice: true,
        requested: ' chrome ',
        runningPlatform: 'windows',
        listDevices: () async => throw StateError('no listing needed'),
        commandFor: flutterRun,
        stop: () async => stopped = true,
      );
      expect(plan.device, 'chrome');
      expect(plan.deviceWasRunning, isFalse);
      expect(stopped, isTrue);
    });

    test(
      'several devices and nothing running refuse, before stopping',
      () async {
        var stopped = false;
        final plan = await prepareLaunch(
          relaunch: true,
          chooseDevice: true,
          // Nothing is connected: no platform names the device.
          runningPlatform: null,
          listDevices: () async => ['windows', 'chrome', 'edge'],
          commandFor: (_) => fail('a refusal must not resolve a command'),
          stop: () async => stopped = true,
        );
        expect(plan.refusal, contains('windows, chrome, edge'));
        expect(plan.refusal, contains('launch_app(device: "windows")'));
        expect(plan.command, isNull);
        expect(stopped, isFalse, reason: 'the app stays up');
      },
    );

    test('one device keeps a fresh launch working as before', () async {
      final plan = await prepareLaunch(
        relaunch: false,
        chooseDevice: true,
        listDevices: () async => ['windows'],
        commandFor: flutterRun,
        stop: () async => fail('a fresh launch has nothing to stop'),
      );
      expect(plan.refusal, isNull);
      // `flutter run` picks the only device, as it did before.
      expect(plan.device, isNull);
      expect('${plan.command}', 'flutter run');
    });

    test('a command that cannot be resolved does not stop the app', () async {
      var stopped = false;
      await expectLater(
        prepareLaunch(
          relaunch: true,
          chooseDevice: true,
          requested: 'windows',
          listDevices: () async => const [],
          commandFor: (_) => throw const FormatException('bad launch.json'),
          stop: () async => stopped = true,
        ),
        throwsFormatException,
      );
      expect(stopped, isFalse);
    });

    test('waiting for a launch in progress refuses nothing', () async {
      // What the "Still building … call launch_app again to keep waiting"
      // answer asks for: a pid file from the launch that is going on, nothing
      // connected yet, no `device`, several devices on the machine. Nothing
      // is chosen, listed or stopped (review of PR #128).
      final inProgress = waitsForRunningLaunch(
        relaunch: false,
        launchRunning: true,
        connected: false,
      );
      var listed = false;
      var stopped = false;
      final plan = await prepareLaunch(
        relaunch: false,
        waitingForLaunch: inProgress,
        chooseDevice: true,
        listDevices: () async {
          listed = true;
          return ['windows', 'chrome', 'edge'];
        },
        commandFor: flutterRun,
        stop: () async => stopped = true,
      );
      expect(inProgress, isTrue);
      expect(plan.refusal, isNull, reason: 'the build going on is waited for');
      expect(plan.device, isNull);
      expect(plan.deviceWasRunning, isFalse);
      expect(listed, isFalse, reason: 'no flutter devices call');
      expect(stopped, isFalse);
    });

    test(
      "the project's own command decides, so no device is refused",
      () async {
        var stopped = false;
        final plan = await prepareLaunch(
          relaunch: true,
          // launch.json carries the command, so `device` is not ours.
          chooseDevice: false,
          requested: 'chrome',
          runningPlatform: 'windows',
          listDevices: () async => ['windows', 'chrome', 'edge'],
          commandFor: (device) {
            expect(device, isNull);
            return const LaunchCommand(['./scripts/run.sh'], fromConfig: true);
          },
          stop: () async => stopped = true,
        );
        expect(plan.refusal, isNull);
        expect(plan.device, isNull);
        expect(stopped, isTrue);
      },
    );
  });

  group('waitsForRunningLaunch', () {
    test('only a launch going on that is not connected is waited for', () {
      // The "Still building" answer has to keep working with no `device` on a
      // machine with several devices (review of PR #128).
      expect(
        waitsForRunningLaunch(
          relaunch: false,
          launchRunning: true,
          connected: false,
        ),
        isTrue,
      );
      // A relaunch stops and builds again.
      expect(
        waitsForRunningLaunch(
          relaunch: true,
          launchRunning: true,
          connected: false,
        ),
        isFalse,
      );
      // Connected: nothing to wait for.
      expect(
        waitsForRunningLaunch(
          relaunch: false,
          launchRunning: true,
          connected: true,
        ),
        isFalse,
      );
      // Nothing running: this call starts the launch.
      expect(
        waitsForRunningLaunch(
          relaunch: false,
          launchRunning: false,
          connected: false,
        ),
        isFalse,
      );
    });
  });

  group('deviceForPlatform', () {
    test('names the desktop device, not a browser or a phone', () {
      // A desktop app runs on the device called windows/macos/linux; a
      // browser or a phone id cannot be read off the platform (field test
      // #346).
      expect(deviceForPlatform('windows'), 'windows');
      expect(deviceForPlatform('macos'), 'macos');
      expect(deviceForPlatform('linux'), 'linux');
      expect(deviceForPlatform('android'), isNull);
      expect(deviceForPlatform('ios'), isNull);
      expect(deviceForPlatform('linux', isWeb: true), isNull);
      expect(deviceForPlatform(null), isNull);
    });
  });

  test('flutterAppsUnder finds apps, not packages or build output', () {
    app('apps/mobile');
    app('packages/ui', main: false);
    app('apps/mobile/build/copy');
    final found = flutterAppsUnder([tmp]);
    expect(found.map((d) => d.path.replaceAll(r'\', '/')), [
      endsWith('apps/mobile'),
    ]);
  });

  test('the VM service URI is read from flutter run output', () {
    expect(
      vmServiceUriIn(
        'Syncing files to device macOS...\n'
        'A Dart VM Service on macOS is available at: http://127.0.0.1:55016/_h5E71gZXxk=/\n'
        'The Flutter DevTools debugger and profiler on macOS is available at: '
        'http://127.0.0.1:55016/_h5E71gZXxk=/devtools/?uri=ws://127.0.0.1:55016/_h5E71gZXxk=/ws\n',
      ),
      'http://127.0.0.1:55016/_h5E71gZXxk=/',
    );
    expect(
      vmServiceUriIn('Debug service listening on ws://127.0.0.1:60001/abc=/ws'),
      'ws://127.0.0.1:60001/abc=/ws',
    );
    expect(vmServiceUriIn('Building macOS application...'), isNull);
  });

  test(
    'the supervisor logs the output, the exit code and clears its pid',
    () async {
      final code = await superviseLaunch([
        tmp.path,
        Platform.resolvedExecutable,
        '--version',
      ]);
      final log = File('${tmp.path}/$launchLogFile').readAsStringSync();
      expect(code, 0);
      expect(log, contains('Dart SDK version'));
      expect(launchExitCodeIn(log), 0);
      expect(launchLogTail(log), isNot(contains('[flutterpilot]')));
      expect(File('${tmp.path}/$launchPidFile').existsSync(), isFalse);
      expect(runningLaunchPid(tmp), isNull);
    },
  );

  test('a command that cannot start is an exit code with the reason', () async {
    final code = await superviseLaunch([tmp.path, './no_such_script.sh']);
    final log = File('${tmp.path}/$launchLogFile').readAsStringSync();
    expect(code, 127);
    expect(launchExitCodeIn(log), 127);
    expect(launchLogTail(log), contains('no_such_script.sh'));
  });

  test('the supervisor starts a batch file named in the app folder', () async {
    // `flutter` is `flutter.bat` on Windows: the supervisor resolves such a
    // name instead of failing with "The system cannot find the file
    // specified" (field test #327).
    File(
      '${tmp.path}/on_path.bat',
    ).writeAsStringSync('@echo off\r\necho started from a batch file\r\n');
    final code = await superviseLaunch([tmp.path, 'on_path.bat']);
    final log = File('${tmp.path}/$launchLogFile').readAsStringSync();
    expect(log, contains('started from a batch file'));
    expect(code, 0);
  }, skip: Platform.isWindows ? false : 'Windows only');

  test('killLaunchTree ends the launch shell and what it started', () async {
    final calls = <(String, List<String>)>[];
    await killLaunchTree(
      4321,
      isWindows: true,
      run: (executable, arguments) async {
        calls.add((executable, arguments));
        return ProcessResult(0, 0, '', '');
      },
    );
    expect(calls, hasLength(1));
    expect(calls.single.$1, 'taskkill');
    // `/T` is the point: the launch is cmd.exe running flutter.bat, and its
    // build and app are children of it (field test #327).
    expect(calls.single.$2, ['/T', '/F', '/PID', '4321']);
  });

  test('killLaunchTree outside Windows does not go through taskkill', () async {
    var called = false;
    await killLaunchTree(
      999999999,
      isWindows: false,
      run: (executable, arguments) async {
        called = true;
        return ProcessResult(0, 0, '', '');
      },
    );
    expect(called, isFalse);
  });

  test('a new launch keeps the previous output', () {
    final log = File('${tmp.path}/$launchLogFile')
      ..createSync(recursive: true)
      ..writeAsStringSync('Slow frame 1454 ms on /home/owner\n');
    startLaunchLog(tmp);
    expect(log.readAsStringSync(), isEmpty);
    expect(
      File('${tmp.path}/$previousLaunchLogFile').readAsStringSync(),
      contains('Slow frame 1454 ms'),
    );
    // A launch that printed nothing does not replace it.
    startLaunchLog(tmp);
    expect(
      File('${tmp.path}/$previousLaunchLogFile').readAsStringSync(),
      contains('Slow frame 1454 ms'),
    );
  });

  test('the log tail keeps the last lines', () {
    final log = [for (var i = 0; i < 100; i++) 'line $i', ''].join('\n');
    final tail = launchLogTail(log, lines: 3);
    expect(tail, 'line 97\nline 98\nline 99');
  });

  launchPhaseTests();
}

void launchPhaseTests() {
  test('launchPhase names the last stage of the build', () {
    expect(launchPhase(''), isNull);
    expect(
      launchPhase(
        'Launching lib/main.dart on iPhone in debug mode...\nRunning Xcode build...',
      ),
      contains('compiling the iOS app'),
    );
    expect(
      launchPhase('Running Xcode build...\nXcode build done.   13.9s\n'),
      contains('installing'),
    );
    expect(
      launchPhase(
        'Running Gradle task \'assembleDebug\'...\nInstalling build/app.apk...',
      ),
      'installing on the device',
    );
    expect(
      launchPhase(
        'Installing and launching...\nSyncing files to device iPhone',
      ),
      contains('first frame'),
    );
  });

  group('macLauncherApp', () {
    test(
      'wraps the executable in a signed app with privacy texts, once',
      () async {
        final tmp = Directory.systemTemp.createTempSync('fp_bundle_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final exe = File('${tmp.path}/fp_server');
        File('/usr/bin/true').copySync(exe.path);
        final support = '${tmp.path}/support';

        final app = await macLauncherApp(exe.path, supportDir: support);
        expect(app, '$support/FlutterPilot.app');
        final plist = File('$app/Contents/Info.plist').readAsStringSync();
        expect(plist, contains('NSCameraUsageDescription'));
        expect(plist, contains('<string>fp_server</string>'));
        final verify = Process.runSync('codesign', ['--verify', app!]);
        expect(verify.exitCode, 0, reason: '${verify.stderr}');

        final bin = File('$app/Contents/MacOS/fp_server');
        final first = bin.statSync().changed;
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        await macLauncherApp(exe.path, supportDir: support);
        expect(bin.statSync().changed, first, reason: 'unchanged: not copied');

        exe.setLastModifiedSync(DateTime(2030));
        await macLauncherApp(exe.path, supportDir: support);
        expect(bin.statSync().changed, isNot(first), reason: 'rebuilt: copied');
        expect(Process.runSync('codesign', ['--verify', app]).exitCode, 0);
      },
      testOn: 'mac-os',
    );
  });
}
