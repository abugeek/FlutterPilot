import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../change_check.dart';
import '../flow_guard.dart';
import '../smoke.dart';
import 'doctor_command.dart';
import 'mcp_command.dart';
import 'smoke_command.dart';

/// `fp check`: hot reload the running app and say what the edits broke.
/// `--hook` is the same as Claude Code or Codex runs it when it is about to
/// finish.
class CheckCommand extends Command<void> {
  CheckCommand() {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        help: 'The Flutter app folder.',
        defaultsTo: '.',
      )
      ..addFlag(
        'install',
        negatable: false,
        help:
            'Have Claude Code or Codex run this whenever it is about to finish '
            'in this project (a Stop hook in .claude/settings.local.json or '
            '.codex/hooks.json).',
      )
      ..addMultiOption(
        'client',
        abbr: 'c',
        allowed: [for (final host in HookHost.values) host.name],
        help:
            'Whose hook to install or remove. Default: the ones this project '
            'uses, else claude.',
      )
      ..addFlag('uninstall', negatable: false, help: 'Undo --install.')
      ..addFlag(
        'stop',
        negatable: false,
        help: 'Stop this project’s warm flow workers.',
      )
      ..addFlag(
        'all',
        negatable: false,
        help: 'Replay every saved flow, including unaffected cases.',
      )
      ..addFlag('hook', negatable: false, hide: true)
      ..addOption('server', hide: true, help: 'The fp_server executable.');
  }

  @override
  final String name = 'check';

  @override
  final String description =
      'Run saved flows headlessly and hot reload a running app. Exit 1 on failure.';

  @override
  Future<void> run() async {
    final args = argResults!;
    final project = p.normalize(
      p.absolute(
        // An agent may have changed its folder since it started.
        args['hook'] as bool
            ? Platform.environment['CLAUDE_PROJECT_DIR'] ?? '.'
            : '.',
        args['project-root'] as String,
      ),
    );
    if (args['stop'] as bool) {
      await FlowGuard(project).stop();
      stdout.writeln('Flow guard stopped.');
      return;
    }
    if (!File(p.join(project, 'pubspec.yaml')).existsSync()) {
      if (args['hook'] as bool) return;
      usageException('No pubspec.yaml in $project.');
    }
    if (args['install'] as bool || args['uninstall'] as bool) {
      final chosen = args['client'] as List<String>;
      final install = args['install'] as bool;
      for (final host in HookHost.values) {
        if (chosen.isNotEmpty
            ? chosen.contains(host.name)
            : !install || HookHost.usedBy(project).contains(host)) {
          if (install && chosen.isEmpty && _tracked(project, host.file)) {
            stdout.writeln(
              'ℹ️ ${host.label}: skipped, as ${host.file} is in git and the '
              'hook names a path of this computer. Add it anyway with '
              '"fp check --install -c ${host.name}", and do not commit it.',
            );
            continue;
          }
          _setHook(project, host, install: install);
        }
      }
      if (install && exitCode == 0) {
        final check = ChangeCheck(project);
        check.done(check.lastEdit());
      }
      return;
    }
    if (args['hook'] as bool) {
      await _hook(project);
      await stderr.flush();
      // A host that left our stdin open still blocks the isolate reading it.
      exit(exitCode);
    }

    final check = ChangeCheck(project);
    final edit = check.lastEdit();
    final (:ran, :problem) = await _check(project);
    if (_unfinished) {
      exitCode = 1;
      return;
    }
    if (ran && problem == null) check.done(edit);
    if (!ran) stdout.writeln('Not checked: $problem');
    if (problem != null) exitCode = 1;
  }

  /// No server startup or stdin read on unchanged turns.
  Future<void> _hook(String project) async {
    final check = ChangeCheck(project);
    final edit = check.lastEdit();
    if (!(argResults!['all'] as bool) && !check.isNew(edit)) return;
    final input = await _hookInput();
    // Set while Claude goes on because of this hook.
    final before = input['stop_hook_active'] == true ? check.blocks : 0;
    if (before >= ChangeCheck.maxBlocks) return check.done(edit);
    final (:ran, :problem) = await _check(project);
    if (_unfinished) {
      // Tell the person and let the agent finish: it has nothing to fix.
      // The edit stays unchecked, so the next turn tries again.
      stdout.writeln(
        jsonEncode({
          'systemMessage':
              'FlutterPilot check ran out of time. No failure was found, but '
              'the change is not verified. Run fp flows.',
        }),
      );
      return;
    }
    if (!ran) return check.done(edit);
    check.done(edit, blocks: problem == null ? 0 : before + 1);
    if (problem == null) return;
    stderr.writeln(
      'FlutterPilot check failed. '
      'Check the failed step against the request. Accept only intentional changes. '
      'Fix regressions and run fp check. If unrelated, explain and finish.',
    );
    exitCode = 2;
  }

  /// Read synchronously: listening to stdin closes descriptor 0 at its end,
  /// the next process's pipe takes that number, and every server a hook
  /// started died at once. In an isolate, as a host may leave the pipe open.
  Future<Map> _hookInput() async {
    if (stdin.hasTerminal) return const {};
    try {
      final text = await Isolate.run(() {
        final bytes = <int>[];
        for (var b = stdin.readByteSync(); b >= 0; b = stdin.readByteSync()) {
          bytes.add(b);
        }
        return utf8.decode(bytes);
      }).timeout(const Duration(seconds: 2));
      return jsonDecode(text) as Map;
    } catch (_) {
      return const {};
    }
  }

  static ({bool ran, String? problem}) _notRun(String why) =>
      (ran: false, problem: why);

  /// Out of time with no failure found: neither a pass nor a problem.
  bool _unfinished = false;

  /// `ran` is false when there is no app to ask; `problem` then says why.
  Future<({bool ran, String? problem})> _check(String project) async {
    final hook = argResults!['hook'] as bool;
    final guard = FlowGuard(project);
    final flows = guard.hasFlows;
    final problems = <String>[];
    try {
      final server = await SmokeCommand.serverCommand(
        project,
        executable: argResults!['server'] as String?,
      );
      void report(String line) {
        if (!hook) {
          stdout.writeln(line);
        } else if (line.startsWith('FAIL ') ||
            line.startsWith('BLOCKED ') ||
            line.startsWith('Evidence ')) {
          stderr.writeln(line);
        }
        if (line.startsWith('FAIL ')) problems.add(line);
        if (line.startsWith('UNFINISHED ')) _unfinished = true;
      }

      // Keep a real failure from either branch when its peer times out.
      Future<({bool ran, String? problem})> timed(
        Future<({bool ran, String? problem})> work,
      ) async {
        try {
          return await work;
        } on TimeoutException catch (e) {
          report('UNFINISHED ${e.message}');
          return _notRun('Timed out.');
        }
      }

      final results = await Future.wait([
        timed(_reload(server)),
        if (flows)
          timed(
            guard
                .run(server, report, all: argResults!['all'] as bool)
                .then(
                  (ok) =>
                      (ran: true, problem: ok ? null : 'Flow checks failed.'),
                ),
          ),
      ]);
      final reload = results.first;
      if (reload.ran) {
        if (reload.problem != null) {
          report('FAIL reload: ${reload.problem}');
        } else {
          report('Reloaded. No compile errors, exceptions or overflows.');
        }
      } else if (flows) {
        report('Live reload skipped: ${reload.problem}');
      } else {
        return reload;
      }
      if (problems.isNotEmpty) _unfinished = false;
      if (flows &&
          results.last.problem != null &&
          problems.isEmpty &&
          !_unfinished) {
        report('FAIL Flow checks incomplete.');
      }
      return (
        ran: true,
        problem: problems.isEmpty ? null : problems.join('\n'),
      );
    } catch (e) {
      final message = 'Check incomplete: $e';
      stderr.writeln(message);
      _unfinished = e is TimeoutException && problems.isEmpty;
      if (_unfinished && !hook) stdout.writeln('UNFINISHED $message');
      return (ran: true, problem: message);
    }
  }

  Future<({bool ran, String? problem})> _reload(
    ({String executable, List<String> args, String? workingDirectory}) server,
  ) async {
    final session = await McpSession.start(
      server.executable,
      [...server.args, '--reload-only', '--no-call-log'],
      workingDirectory: server.workingDirectory,
      clientName: 'flutterpilot-check',
    );
    try {
      final reload = await session.call(
        'hot_reload',
        const {},
        timeout: const Duration(seconds: 45),
      );
      return verdict(reload);
    } finally {
      await session.close();
    }
  }

  /// What a hot_reload answer says about the code: a problem in it, nothing
  /// wrong, or that no reload happened for a reason outside it.
  static ({bool ran, String? problem}) verdict(McpAnswer reload) {
    final text = reload.text.trim();
    if (reload.isError &&
        (text.startsWith('No answer to tools/call in ') ||
            text.startsWith('No answer from the app within '))) {
      throw TimeoutException(text);
    }
    if (!reload.isError && reload.structured?['status'] == 'clean') {
      return (ran: true, problem: null);
    }
    // A successful RPC alone confirms neither settlement nor the error read.
    final found =
        !reload.isError ||
        text.contains('Syntax errors on disk:') ||
        const {'error', 'overflow'}.contains(reload.structured?['status']) ||
        text.contains('the code does not compile') ||
        // It failed, and finding out where took too long.
        text.contains('HINT: usually a compile error');
    if (!found) {
      return _notRun(
        text == 'Not connected'
            ? 'no app of this project is running (flutter run, or launch_app).'
            : text.split('\n').first,
      );
    }
    return (
      ran: true,
      problem: !reload.isError
          ? 'Reload verification incomplete. $text'
          : text.length > 3000
          ? '${text.substring(0, 3000)}…'
          : text,
    );
  }

  void _setHook(String project, HookHost host, {required bool install}) {
    final file = File(p.join(project, host.file));
    var settings = <String, dynamic>{};
    if (file.existsSync()) {
      try {
        settings = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      } catch (_) {
        stdout.writeln('❌ ${file.path} is not valid JSON; nothing changed.');
        exitCode = 1;
        return;
      }
    } else if (!install) {
      stdout.writeln('✅ ${host.label}: no hook to remove.');
      return;
    }
    final changed = ChangeCheck.withStopHook(
      settings,
      install ? _handler(host, project) : null,
    );
    if (changed.isEmpty) {
      file.deleteSync();
    } else {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(changed)}\n',
      );
    }
    stdout.writeln(
      install
          ? '✅ ${host.label} now runs "fp check" when it is about to finish '
                'in this project. Saved flows run even without a running app. '
                'Silent on success or when no Dart file or flow changed.\n'
                '   In ${host.file} (yours, not for git); undo with '
                '"fp check --uninstall".'
                '${host == HookHost.codex ? '\n   Codex runs a new hook only '
                          'once you trust it: open Codex here and type '
                          '/hooks.' : ''}'
          : '✅ ${host.label}: removed.',
    );
  }

  static bool _tracked(String project, String file) {
    try {
      return Process.runSync('git', [
            '-C',
            project,
            'ls-files',
            '--error-unmatch',
            file,
          ]).exitCode ==
          0;
    } on ProcessException {
      return false;
    }
  }

  /// What starts this CLI in a shell. Git Bash, where Claude Code runs hooks
  /// on Windows, finds `fp.bat` only by its whole name; and pub's folder of
  /// programs may be on no PATH, with a script of the older name used instead.
  static String shellCommand({
    String? path,
    Map<String, String>? environment,
    bool? isWindows,
  }) {
    for (final name in const ['fp', 'flutterpilot']) {
      final found = DoctorCommand.findOnPath(name, path: path);
      if (found != null) return p.basename(found);
    }
    final env = environment ?? Platform.environment;
    final windows = isWindows ?? Platform.isWindows;
    final cache =
        env['PUB_CACHE'] ??
        (windows
            ? p.join(env['LOCALAPPDATA'] ?? '', 'Pub', 'Cache')
            : p.join(env['HOME'] ?? '', '.pub-cache'));
    final file = File(p.join(cache, 'bin', windows ? 'fp.bat' : 'fp'));
    return file.existsSync() ? file.path.replaceAll(r'\', '/') : 'fp';
  }

  /// A compiled CLI by its path, else as [shellCommand] finds it.
  static Map<String, dynamic> _handler(HookHost host, String project) {
    final self = Platform.resolvedExecutable;
    final compiled = !p.basenameWithoutExtension(self).startsWith('dart');
    final named = shellCommand();
    // Codex takes one command line, and its folder may be another.
    if (host == HookHost.codex) {
      return codexHandler(compiled ? self : named, project);
    }
    return {
      'type': 'command',
      if (compiled) ...{
        'command': self,
        'args': ['check', '--hook'],
      } else
        'command': named.contains(' ')
            ? '"$named" check --hook'
            : '$named check --hook',
      'timeout': 130,
    };
  }

  static Map<String, dynamic> codexHandler(String fp, String project) => {
    'type': 'command',
    'command': '"$fp" check --hook -p "$project"',
    // Run by PowerShell, where a quoted path is a string without the `&`.
    if (Platform.isWindows)
      'commandWindows': '& "$fp" check --hook -p "$project"',
    'timeout': 130,
    'statusMessage': 'Checking Flutter changes',
  };
}

/// An agent that can run `fp check` before it finishes.
enum HookHost {
  claude('Claude Code', '.claude/settings.local.json', McpClient.claude),
  codex('Codex', '.codex/hooks.json', McpClient.codex);

  const HookHost(this.label, this.file, this.client);

  final String label;
  final String file;
  final McpClient client;

  static List<HookHost> usedBy(String project) {
    final clients = McpInstallCommand.detectClients(project);
    final used = [
      for (final host in values)
        if (clients.contains(host.client)) host,
    ];
    return used.isEmpty ? const [claude] : used;
  }
}
