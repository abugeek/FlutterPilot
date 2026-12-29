import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import 'smoke_command.dart';

class FlowsCommand extends Command<void> {
  @override
  String get name => 'flows';

  @override
  String get description =>
      'Run JSON action chains in fresh headless apps. Defaults to flutterpilot/flows/*.json.';

  FlowsCommand() {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        defaultsTo: '.',
        help: 'Flutter app folder.',
      )
      ..addOption(
        'workers',
        abbr: 'j',
        defaultsTo: '2',
        help: 'Maximum concurrent apps.',
      )
      ..addOption(
        'accept',
        help:
            'Accept one intentional text change using the command printed on failure.',
      )
      ..addOption('local', help: 'FlutterPilot checkout.')
      ..addOption('server', help: 'Server executable.');
  }

  @override
  Future<void> run() async {
    final args = argResults!;
    final project = p.normalize(p.absolute(args['project-root'] as String));
    final workers = int.tryParse(args['workers'] as String);
    if (workers == null || workers < 1) {
      usageException('Choose a positive --workers count.');
    }
    if (args['accept'] case final String id) {
      if (args.rest.length != 1) {
        usageException('Use the exact command from the failed check.');
      }
      return runHeadlessCommand(project, args, [
        '--flow-workers=$workers',
        '--flow-accept=$id',
        '--',
        args.rest.single,
      ]);
    }
    await runHeadlessCommand(project, args, [
      '--flow-workers=$workers',
      '--',
      for (final path in args.rest) p.absolute(path),
    ]);
  }

  static Future<void> runHeadlessCommand(
    String project,
    ArgResults args,
    List<String> options,
  ) async {
    final server = await SmokeCommand.serverCommand(
      project,
      executable: args['server'] as String?,
      local: args['local'] as String?,
    );
    // One server owns the build, all the shells and their VM connections.
    final process = await Process.start(
      server.executable,
      [...server.args, ...options],
      workingDirectory: server.workingDirectory,
      mode: ProcessStartMode.inheritStdio,
    );
    final signals =
        [ProcessSignal.sigint, if (!Platform.isWindows) ProcessSignal.sigterm]
            .map(
              (signal) => signal.watch().listen((_) {
                // Windows sends Ctrl+C to the console group. Killing the server
                // here would prevent its own handler from cleaning up the shells.
                if (!Platform.isWindows) process.kill(signal);
              }),
            )
            .toList();
    try {
      exitCode = await process.exitCode;
    } finally {
      for (final signal in signals) {
        await signal.cancel();
      }
    }
  }
}
