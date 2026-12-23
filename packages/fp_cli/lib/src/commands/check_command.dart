import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../change_check.dart';
import '../smoke.dart';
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
      ..addFlag('hook', negatable: false, hide: true)
      ..addOption('server', hide: true, help: 'The fp_server executable.');
  }

  @override
  final String name = 'check';

  @override
  final String description =
      'Hot reload the running app and report compile errors, new exceptions '
      'and overflows. Exit code 1 if there are any.';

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
          _setHook(project, host, install: install);
        }
      }
      return;
    }
    if (args['hook'] as bool) return _hook(project);

    final check = ChangeCheck(project);
    final edit = check.lastEdit();
    final (:ran, :problem) = await _check(project);
    if (ran) check.done(edit);
    stdout.writeln(
      !ran
          ? 'Not checked: $problem'
          : problem ?? 'Reloaded. No compile errors, exceptions or overflows.',
    );
    if (problem != null) exitCode = 1;
  }

  /// Silent unless the app is running and the edits broke it: a hook that
  /// talks when it has nothing to say costs tokens on every turn.
  Future<void> _hook(String project) async {
    final check = ChangeCheck(project);
    final edit = check.lastEdit();
    if (!check.isNew(edit)) return;
    final input = await _hookInput();
    // Set while Claude goes on because of this hook.
    final before = input['stop_hook_active'] == true ? check.blocks : 0;
    if (before >= ChangeCheck.maxBlocks) return check.done(edit);
    final (:ran, :problem) = await _check(
      project,
    ).timeout(const Duration(seconds: 45), onTimeout: () => _notRun(''));
    if (!ran) return;
    check.done(edit, blocks: problem == null ? 0 : before + 1);
    if (problem == null) return;
    stderr.writeln(
      'FlutterPilot reloaded the running app with your changes:\n$problem\n'
      'Fix this before you finish. If your changes are not the cause, say so '
      'and finish.',
    );
    exitCode = 2;
  }

  Future<Map> _hookInput() async {
    if (stdin.hasTerminal) return const {};
    try {
      final text = await stdin
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 2));
      return jsonDecode(text) as Map;
    } catch (_) {
      return const {};
    }
  }

  static ({bool ran, String? problem}) _notRun(String why) =>
      (ran: false, problem: why);

  /// `ran` is false when there is no app to ask; `problem` then says why.
  Future<({bool ran, String? problem})> _check(String project) async {
    final server = await SmokeCommand.serverCommand(
      project,
      executable: argResults!['server'] as String?,
    );
    final session = await McpSession.start(
      server.executable,
      [...server.args, '--reload-only', '--no-call-log'],
      workingDirectory: server.workingDirectory,
      clientName: 'flutterpilot-check',
    );
    try {
      final reload = await session.call('hot_reload', const {});
      return verdict(reload);
    } finally {
      await session.close();
    }
  }

  /// What a hot_reload answer says about the code: a problem in it, nothing
  /// wrong, or that no reload happened for a reason outside it.
  static ({bool ran, String? problem}) verdict(McpAnswer reload) {
    final text = reload.text.trim();
    if (!reload.isError) return (ran: true, problem: null);
    final found =
        const {'error', 'overflow'}.contains(reload.structured?['status']) ||
        text.contains('the code does not compile');
    if (!found) {
      return _notRun(
        text == 'Not connected'
            ? 'no app of this project is running (flutter run, or launch_app).'
            : text.split('\n').first,
      );
    }
    return (
      ran: true,
      problem: text.length > 3000 ? '${text.substring(0, 3000)}…' : text,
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
                'in this project, and goes on if its changes broke the running '
                'app. It says nothing when all is well, no Dart file changed '
                'or no app runs.\n'
                '   In ${host.file} (yours, not for git); undo with '
                '"fp check --uninstall".'
                '${host == HookHost.codex ? '\n   Codex runs a new hook only '
                          'once you trust it: open Codex here and type '
                          '/hooks.' : ''}'
          : '✅ ${host.label}: removed.',
    );
  }

  /// A compiled CLI by its path, else `fp` as a shell finds it.
  static Map<String, dynamic> _handler(HookHost host, String project) {
    final self = Platform.resolvedExecutable;
    final compiled = !p.basenameWithoutExtension(self).startsWith('dart');
    // Codex takes one command line, and its folder may be another.
    if (host == HookHost.codex) {
      return codexHandler(compiled ? self : 'fp', project);
    }
    return {
      'type': 'command',
      if (compiled) ...{
        'command': self,
        'args': ['check', '--hook'],
      } else
        'command': 'fp check --hook',
      'timeout': 60,
    };
  }

  static Map<String, dynamic> codexHandler(String fp, String project) => {
    'type': 'command',
    'command': '"$fp" check --hook -p "$project"',
    // Run by PowerShell, where a quoted path is a string without the `&`.
    if (Platform.isWindows)
      'commandWindows': '& "$fp" check --hook -p "$project"',
    'timeout': 60,
    'statusMessage': 'Checking the running app',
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
