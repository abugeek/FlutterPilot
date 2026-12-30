import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/change_check.dart';
import 'package:flutterpilot_cli/src/commands/check_command.dart';
import 'package:flutterpilot_cli/src/smoke.dart';
import 'package:test/test.dart';

void main() {
  group('which edits are new', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('fp_check_'));
    tearDown(() => root.deleteSync(recursive: true));

    File write(String path, DateTime at) => File('${root.path}/$path')
      ..createSync(recursive: true)
      ..setLastModifiedSync(at);

    test(
      'adding a flow link triggers the hook even if its target is missing',
      () {
        final check = ChangeCheck(root.path);
        check.done(check.lastEdit());
        Link(
          '${root.path}/flutterpilot/flows/example.json',
        ).createSync('${root.path}/missing.json', recursive: true);
        expect(check.isNew(check.lastEdit()), true);
      },
      skip: Platform.isWindows,
    );

    test(
      'same-size edits, launch arguments and declared assets trigger the hook',
      () {
        final check = ChangeCheck(root.path);
        final at = DateTime(2026);
        final source = write('lib/main.dart', at)..writeAsStringSync('old');
        final spec = write('pubspec.yaml', at)
          ..writeAsStringSync(
            'name: a\nflutter:\n  assets: [images/, icon.png]',
          );
        final image = write('images/logo.png', at);
        final variant = write('2.0x/icon.png', at);
        final command = write('flutterpilot/launch.json', at);
        for (final file in [source, image, variant, command, spec]) {
          file.setLastModifiedSync(at);
          check.done(check.lastEdit());
          expect(check.isNew(check.lastEdit()), isFalse);
          file
            ..writeAsStringSync('new')
            ..setLastModifiedSync(at);
          expect(check.isNew(check.lastEdit()), isTrue);
        }
      },
    );

    test('edits under a configured non-lib target wake the hook', () {
      final check = ChangeCheck(root.path);
      final at = DateTime(2026);
      final launch = write('flutterpilot/launch.json', at);
      for (final flags in [
        ['-t', 'test/dev.dart'],
        ['--target=test/dev.dart'],
      ]) {
        launch.writeAsStringSync(
          jsonEncode({
            'command': ['flutter', 'run', ...flags],
          }),
        );
        final target = write('test/dev.dart', at);
        check.done(check.lastEdit());
        target.deleteSync();
        expect(check.isNew(check.lastEdit()), isTrue);
      }
    });

    test('nothing until a Dart file changes, here or in a folder package', () {
      write('app/lib/main.dart', DateTime(2026, 1, 1));
      write('shared/lib/shared.dart', DateTime(2025, 1, 1));
      write(
        'app/.dart_tool/package_config.json',
        DateTime(2026),
      ).writeAsStringSync(
        jsonEncode({
          'packages': [
            {'name': 'app', 'rootUri': '../'},
            {'name': 'shared', 'rootUri': '../../shared'},
            {'name': 'http', 'rootUri': 'file:///nowhere/http'},
          ],
        }),
      );
      final check = ChangeCheck('${root.path}/app');
      expect(check.isNew(check.lastEdit()), isTrue);
      check.done(check.lastEdit(), blocks: 1);
      expect(check.isNew(check.lastEdit()), isFalse);
      expect(check.blocks, 1);

      final other = write('app/lib/older.dart', DateTime(2020));
      check.done(check.lastEdit());
      other.deleteSync();
      expect(check.isNew(check.lastEdit()), isTrue);
      check.done(check.lastEdit());
      write('app/lib/notes.md', DateTime(2026, 2, 1));
      expect(check.isNew(check.lastEdit()), isFalse);
      write('shared/lib/shared.dart', DateTime(2026, 2, 1));
      expect(check.isNew(check.lastEdit()), isTrue);
      check.done(check.lastEdit());
      write('app/flutterpilot/scenarios/local.json', DateTime(2026, 2, 1));
      expect(check.isNew(check.lastEdit()), isTrue);
    });
  });

  // Every hook run used to end in "Could not initialize FlutterPilot": the
  // server got a closed stdin once the hook had read its own to the end.
  test(
    'a hook given its input can still start the server',
    () async {
      final root = Directory.systemTemp.createTempSync('fp_hook_');
      addTearDown(() => root.deleteSync(recursive: true));
      File('${root.path}/pubspec.yaml').writeAsStringSync('name: app');
      final main = File('${root.path}/lib/main.dart')
        ..createSync(recursive: true);
      final server = File('${root.path}/server')
        ..writeAsStringSync(r'''
#!/bin/sh
while read -r line; do
  id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
  [ -n "$id" ] && echo "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"isError\":true,\"content\":[{\"type\":\"text\",\"text\":\"Not connected\"}]}}"
done
''');
      Process.runSync('chmod', ['+x', server.path]);
      final cli = '${root.path}/fp.dill';
      Process.runSync(Platform.resolvedExecutable, [
        'compile',
        'kernel',
        'bin/fp.dart',
        '-o',
        cli,
      ]);
      for (var i = 0; i < 4; i++) {
        main.writeAsStringSync('// edit $i');
        final hook = await Process.start(Platform.resolvedExecutable, [
          cli,
          'check',
          '--hook',
          '-p',
          root.path,
          '--server',
          server.path,
        ]);
        hook.stdin.writeln('{"stop_hook_active":false}');
        await hook.stdin.close();
        final said = await hook.stderr.transform(utf8.decoder).join();
        expect(said, isNot(contains('Could not initialize')));
        expect(await hook.exitCode, 0);
      }

      // Out of time is neither a pass nor something for the agent to fix.
      File(
        '${root.path}/flutterpilot/flows/a.json',
      ).createSync(recursive: true);
      final guard = '${root.path}/.dart_tool/flutterpilot';
      server.writeAsStringSync(
        server.readAsStringSync().replaceFirst('while read', '''
case "\$*" in *--flow-guard*)
  printf '%s\\n' '"UNFINISHED Still running"' 1 >> "$guard/guard.\$(cat "$guard/guard.request")"
  exit;;
esac
while read'''),
      );
      Future<ProcessResult> check(List<String> args) => Process.run(
        Platform.resolvedExecutable,
        [cli, 'check', ...args, '-p', root.path, '--server', server.path],
      );
      for (var i = 0; i < 2; i++) {
        final hook = await check(['--hook']);
        expect(hook.exitCode, 0, reason: '${hook.stderr}');
        expect(hook.stdout, contains('not verified'), reason: 'run $i');
      }
      expect((await check([])).exitCode, 1);

      // A deadline on one branch must not swallow the other's failure.
      final slow = server.readAsStringSync();
      server.writeAsStringSync(
        slow.replaceAll('Not connected', 'Syntax errors on disk: broken'),
      );
      final failed = await check(['--hook']);
      expect(failed.exitCode, 2);
      expect(failed.stderr, contains('broken'));
      expect(failed.stdout, isNot(contains('No failure')));

      main.writeAsStringSync('// next edit');
      server.writeAsStringSync(
        slow
            .replaceAll('Not connected', 'No answer to tools/call in 45 s.')
            .replaceFirst("""'"UNFINISHED Still running"' 1""", '0'),
      );
      final timeout = await check([]);
      expect(timeout.exitCode, 1);
      expect(timeout.stdout, contains('UNFINISHED'));
      final retry = await check(['--hook']);
      expect(retry.exitCode, 0);
      expect(retry.stdout, contains('not verified'));
    },
    testOn: '!windows',
    timeout: const Timeout(Duration(minutes: 2)),
  );

  group('the Stop hook in the settings', () {
    const other = {'type': 'command', 'command': 'say done'};
    const ours = {'type': 'command', 'command': 'fp check --hook'};
    final settings = <String, dynamic>{
      'permissions': {'allow': <String>[]},
      'hooks': <String, dynamic>{
        'Stop': [
          {
            'hooks': [other],
          },
        ],
      },
    };

    test('is added beside others, once, and removed without a trace', () {
      final once = ChangeCheck.withStopHook(settings, ours);
      final twice = ChangeCheck.withStopHook(once, {
        'type': 'command',
        'command': '/new/fp',
        'args': ['check', '--hook'],
      });
      expect((once['hooks'] as Map)['Stop'], hasLength(2));
      expect((twice['hooks'] as Map)['Stop'], hasLength(2));
      expect(jsonEncode(twice), contains('/new/fp'));
      expect(ChangeCheck.withStopHook(twice, null), settings);
      expect(ChangeCheck.withStopHook({}, null), isEmpty);
    });
  });

  // Field case: only a script named `flutterpilot` was on the PATH, and the
  // hook ran `fp`.
  test('the hook starts the CLI by a name that is there', () {
    final root = Directory.systemTemp.createTempSync('fp_path_');
    addTearDown(() => root.deleteSync(recursive: true));
    final bin = Directory('${root.path}/bin')..createSync();
    String command() => CheckCommand.shellCommand(
      path: root.path,
      environment: {'PUB_CACHE': root.path},
      isWindows: Platform.isWindows,
    );
    expect(command(), 'fp');
    final pub = Platform.isWindows ? 'fp.bat' : 'fp';
    File('${bin.path}/$pub').createSync();
    expect(command(), endsWith('/bin/$pub'));
    File('${root.path}/flutterpilot').createSync();
    expect(command(), 'flutterpilot');
    File('${root.path}/$pub').createSync();
    expect(command(), pub);
  });

  test('Codex gets one command line that names the project', () {
    final codex = CheckCommand.codexHandler('/x/fp', '/my app');
    expect(codex['command'], '"/x/fp" check --hook -p "/my app"');
    // Its hook is recognized as ours, to replace and to remove.
    final file = ChangeCheck.withStopHook({}, codex);
    expect(ChangeCheck.withStopHook(file, codex), file);
    expect(ChangeCheck.withStopHook(file, null), isEmpty);
  });

  test('the hook goes to the agents the project uses, else to Claude', () {
    final root = Directory.systemTemp.createTempSync('fp_hosts_');
    addTearDown(() => root.deleteSync(recursive: true));
    expect(HookHost.usedBy(root.path), [HookHost.claude]);
    Directory('${root.path}/.codex').createSync();
    expect(HookHost.usedBy(root.path), [HookHost.codex]);
    File('${root.path}/.mcp.json').writeAsStringSync('{}');
    expect(HookHost.usedBy(root.path), HookHost.values);
  });

  test('an applied reload still needs evidence of a clean screen', () {
    for (final status in ['unverified', null]) {
      final answer = McpAnswer(
        false,
        'Applied. Error check unavailable.',
        const [],
        status == null ? null : {'status': status},
      );
      expect(CheckCommand.verdict(answer).problem, isNotNull);
    }
  });

  test('a reload deadline is unfinished, not an absent app', () {
    for (final message in [
      'No answer to tools/call in 45 s. Check the app before retrying.',
      'No answer from the app within 5 s, so it cannot take a hot reload now; nothing was reloaded.',
    ]) {
      expect(
        () => CheckCommand.verdict(McpAnswer(true, message, const [])),
        throwsA(isA<TimeoutException>()),
      );
    }
  });

  test('only a fault in the code is a problem', () {
    McpAnswer failed(String text, [Map<String, dynamic>? structured]) =>
        McpAnswer(true, text, const [], structured);
    final clean = CheckCommand.verdict(
      McpAnswer(false, 'Applied', const [], {'status': 'clean'}),
    );
    expect(clean, (ran: true, problem: null));
    for (final answer in [
      failed('reloadSources failed. Syntax errors on disk:\nlib/a.dart:1:2'),
      failed('Applied hot reload — ERRORS DETECTED', {'status': 'error'}),
      failed('reloadSources failed: the code does not compile.\nlib/a.dart'),
      failed('reloadSources failed: \nHINT: usually a compile error — run it'),
    ]) {
      expect(CheckCommand.verdict(answer).ran, isTrue);
      expect(CheckCommand.verdict(answer).problem, answer.text);
    }
    expect(CheckCommand.verdict(failed('Not connected')), (
      ran: false,
      problem:
          'no app of this project is running (flutter run, or launch_app).',
    ));
  });
}
