import 'dart:convert';
import 'dart:io';
import 'package:args/command_runner.dart';

import 'mcp_command.dart';
import '../start_command.dart';

/// Command to run the Flutter app and auto-launch FlutterPilot server.
class DevCommand extends Command<void> {
  @override
  final String name = 'dev';

  @override
  final List<String> aliases = const ['run'];

  @override
  final String description =
      'Runs the Flutter app in debug mode and automatically hooks the FlutterPilot MCP Server.';

  DevCommand() {
    argParser
      ..addOption(
        'device',
        abbr: 'd',
        help:
            'Target device id or name (e.g. macos, chrome, emulator-5554, iphone).',
      )
      ..addOption(
        'target',
        abbr: 't',
        help: 'Main entrypoint file path (e.g. lib/main.dart).',
        defaultsTo: 'lib/main.dart',
      );
  }

  @override
  Future<void> run() async {
    final device = argResults?['device'] as String?;
    final target = argResults?['target'] as String? ?? 'lib/main.dart';

    // The MCP server auto-discovers the app through this file.
    final flutterArgs = [
      'run',
      '-t',
      target,
      '--vmservice-out-file=.dart_tool/flutterpilot_vm_uri',
    ];
    if (device != null && device.isNotEmpty) {
      flutterArgs.addAll(['-d', device]);
      // As browserFlagsFor in fp_server: Chrome stops drawing a window that
      // another one covers, and taps then show nothing.
      if (const {'chrome', 'edge'}.contains(device.toLowerCase())) {
        flutterArgs.addAll(const [
          '--web-browser-flag=--disable-backgrounding-occluded-windows',
          '--web-browser-flag=--disable-features=CalculateNativeWinOcclusion',
        ]);
      }
    }

    if (!McpInstallCommand.isConfigured(Directory.current.path)) {
      stdout.writeln(
        'ℹ️ No MCP client in this project uses FlutterPilot yet: run '
        '"flutterpilot mcp install" (Claude Code, Cursor, VS Code, Codex, '
        'Gemini CLI and more).',
      );
    }
    stdout.writeln('🚀 Starting Flutter app: flutter ${flutterArgs.join(" ")}');

    // `flutter` is `flutter.bat` on Windows: a bare name is not found without
    // a shell (field test #327).
    final process = await startProgram([
      'flutter',
      ...flutterArgs,
    ], mode: ProcessStartMode.normal);

    final uriRegex = RegExp(
      r'http://(127\.0\.0\.1|localhost):(\d+)/([a-zA-Z0-9_-]+=*)',
    );
    bool serverStarted = false;

    process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
      line,
    ) {
      stdout.writeln(line);

      if (!serverStarted && uriRegex.hasMatch(line)) {
        final match = uriRegex.firstMatch(line);
        if (match != null) {
          serverStarted = true;
          final uri = match.group(0)!;
          stdout.writeln(
            '\n✨ [FlutterPilot] Auto-detected Flutter VM Service: $uri',
          );
          stdout.writeln(
            '✨ [FlutterPilot] The MCP server auto-discovers this app (.dart_tool/flutterpilot_vm_uri).\n',
          );
        }
      }
    });

    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          stderr.writeln(line);
        });

    // Forward stdin to allow hot-reload (r, R, q) in terminal
    stdin.pipe(process.stdin);

    final exitCode = await process.exitCode;
    exit(exitCode);
  }
}
