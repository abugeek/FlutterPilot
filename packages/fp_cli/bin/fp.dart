import 'dart:io';
import 'package:args/command_runner.dart';
import 'package:flutterpilot_cli/flutterpilot_cli.dart';

Future<void> main(List<String> args) async {
  final runner =
      CommandRunner<void>(
          'flutterpilot',
          'Official CLI for FlutterPilot — AI-native runtime introspection & dev tooling for Flutter.',
        )
        ..addCommand(SetupCommand())
        ..addCommand(UpgradeCommand())
        ..addCommand(InitCommand())
        ..addCommand(DevCommand())
        ..addCommand(McpCommand())
        ..addCommand(DoctorCommand())
        ..addCommand(TestCommand())
        ..addCommand(AuditCommand())
        ..addCommand(StatsCommand())
        ..addCommand(CheckCommand())
        ..addCommand(SmokeCommand())
        ..addCommand(FlowsCommand())
        ..addCommand(ExploreCommand())
        ..addCommand(SessionCommand())
        ..addCommand(FeatureCommand())
        ..addCommand(MigrateCommand());
  runner.argParser.addFlag(
    'version',
    negatable: false,
    help: 'Print the version of this CLI.',
  );

  try {
    if (args.length == 1 && args.single == '--version') {
      stdout.writeln('FlutterPilot ${(await CliInstall.detect()).label}');
      return;
    }
    await runner.run(args);
  } on UsageException catch (e) {
    stderr.writeln(e.message);
    stderr.writeln(e.usage);
    exit(64);
  } catch (e, st) {
    stderr.writeln('Unexpected error: $e\n$st');
    exit(1);
  }
}
