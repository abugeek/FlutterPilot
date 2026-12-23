import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import 'doctor_command.dart';
import 'init_command.dart';
import 'mcp_command.dart';

/// `fp setup`: everything between installing the CLI and asking an agent to
/// drive the app — `init`, `mcp install` and what `doctor` finds left to do.
class SetupCommand extends Command<void> {
  SetupCommand({InitCommand? init, McpInstallCommand? mcp})
    : _init = init ?? InitCommand(guided: true),
      _mcp = mcp ?? McpInstallCommand(guided: true) {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        help: 'The Flutter app to set up.',
        defaultsTo: '.',
      )
      ..addMultiOption(
        'client',
        abbr: 'c',
        allowed: _mcp.argParser.options['client']!.allowed,
        help:
            'The AI clients to connect. Default: the ones this project has '
            'settings for, else Claude Code.',
      )
      ..addOption(
        'tools',
        allowed: _mcp.argParser.options['tools']!.allowed,
        help: 'core lists a short set of tools; the default is all.',
      )
      ..addOption(
        'source',
        allowed: _init.argParser.options['source']!.allowed,
        help: 'Where the packages come from (see "fp init --help").',
      )
      ..addOption('ref', help: 'The git branch, tag or commit to use.')
      ..addOption('local', help: 'Use a local FlutterPilot checkout.');
  }

  final InitCommand _init;
  final McpInstallCommand _mcp;

  @override
  final String name = 'setup';

  @override
  final String description =
      'Sets this Flutter app up in one go: adds and wires the packages, '
      'connects your AI client and checks the result. Safe to run again.';

  @override
  Future<void> run() async {
    final args = argResults!;
    final project = p.normalize(p.absolute(args['project-root'] as String));
    List<String> pass(List<String> names) => [
      for (final name in names)
        if (args[name] case final String value) ...['--$name', value],
    ];
    Future<void> step(String title, Command<void> command, List<String> args) {
      stdout.writeln('\n$title');
      return (CommandRunner<void>(
        'fp',
        '',
      )..addCommand(command)).run([command.name, '-p', project, ...args]);
    }

    final before = exitCode;
    await step('1/2  The app', _init, pass(['source', 'ref', 'local']));
    // It said why; without its packages there is nothing to connect to.
    if (exitCode != before) return;
    await step('2/2  Your AI client', _mcp, [
      for (final client in args['client'] as List<String>) ...['-c', client],
      ...pass(['tools', 'local']),
    ]);
    if (exitCode != before) return;

    final left = [
      for (final check in DoctorCommand.checkProject(project))
        if (check.fix != null) check,
    ];
    if (left.isNotEmpty) {
      stdout.writeln('\nLeft for you (the rest works without):');
      for (final check in left) {
        stdout.writeln('  • ${check.title}\n     → ${check.fix}');
      }
    }
    stdout.writeln(
      '\nReady. Restart your AI client in this folder and ask it, for '
      'example:\n'
      '  "Launch the app and tell me what is on the screen."\n'
      'Claude Code and Codex can also check the running app before they say '
      'they are done: "fp check --install".\n'
      '"fp doctor" checks the setup again; "fp upgrade" updates everything.',
    );
  }
}
