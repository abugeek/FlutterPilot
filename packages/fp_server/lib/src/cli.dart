import 'dart:io';
import 'package:args/args.dart';
import 'package:logging/logging.dart' as logging;

import '../fp_server.dart';
import 'app_launcher.dart';
import 'redaction.dart';
import 'tool_profiles.dart';

/// The `fp_server` command: parses [args], starts the MCP server
/// on stdio and runs until SIGINT. The executable (bin/) is just this, so a
/// package that depends on fp_server can compile the same server
/// (what `flutterpilot mcp install` does when the CLI came from pub.dev).
Future<void> runFlutterPilotServer(List<String> args) async {
  // launch_app's detached helper: runs the app's launch command and keeps
  // its output and pid on disk (app_launcher.dart).
  if (args.isNotEmpty && args.first == superviseFlag) {
    exit(await superviseLaunch(args.sublist(1)));
  }
  final parser = ArgParser()
    ..addOption(
      'uri',
      abbr: 'u',
      help: 'The VM Service URI of the running Flutter app.',
    )
    ..addFlag(
      'allow-destructive',
      abbr: 'd',
      help: 'Allow non-SELECT queries on databases.',
      negatable: false,
    )
    ..addFlag(
      'allow-remote',
      help:
          'Allow connecting to non-local VM Service endpoints. Use only with authenticated/private networks.',
      negatable: false,
    )
    ..addOption(
      'remote-token',
      help:
          'Optional additional token that must match the VM-service URI path when using --allow-remote.',
    )
    ..addOption(
      'project-root',
      abbr: 'p',
      help:
          'Path to the Flutter project root (where pubspec.yaml lives). '
          'Used to find the app flutter run started there. '
          'Defaults to the current working directory.',
    )
    ..addFlag(
      'static-tools',
      help:
          'List every tool from the start and never change the list. For MCP '
          "clients that don't refresh it after tools/list_changed (they would "
          'keep a stale list); a tool that cannot work on the connected app '
          'says why when called.',
      negatable: false,
    )
    ..addOption(
      'tools',
      allowed: ['core', 'all'],
      defaultsTo: 'all',
      help:
          'Which tools to list. "core": a short set (29 names) for a client '
          'that counts tools across every server it runs; "all" (default): '
          'every tool that works for the app.',
    )
    ..addFlag(
      'trace',
      negatable: false,
      help: 'Include call stage timings in fp stats (requires call logging).',
    )
    ..addFlag(
      'observer',
      negatable: false,
      help: 'Only inspect the app. Never acquire the writer lease.',
    )
    ..addFlag(
      'reload-only',
      negatable: false,
      hide: true,
      help: 'For fp check: inspect and hot reload, whoever drives the app.',
    )
    ..addFlag(
      'call-log',
      defaultsTo: true,
      help:
          'Note each tool call (name, time, size, kind of failure; no '
          'arguments or results) in the project\'s '
          '.dart_tool/flutterpilot_calls.jsonl for "flutterpilot stats".',
    )
    ..addFlag(
      'output-schemas',
      negatable: false,
      help:
          'Advertise an MCP outputSchema for the two task-07 pilot families '
          '(audit_screen_health, navigate_to). Off by default: the spec gates '
          'advertisement on a demonstrated client benefit, and none exists yet. '
          'The model-facing tool-list projection is unchanged; the client wire '
          'list grows by ~1.3 KB.',
    )
    ..addFlag('flow-guard', hide: true, negatable: false)
    ..addOption('flow-workers', hide: true)
    ..addFlag('explore-changed', hide: true, negatable: false)
    ..addOption('flow-accept', hide: true)
    ..addFlag('explore-save-flows', hide: true, negatable: false)
    ..addOption('explore-seconds', hide: true)
    ..addOption('explore-seed', hide: true)
    ..addOption('explore-scenario', hide: true)
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.')
    ..addOption(
      'log-level',
      help: 'Log level (fine, info, warning, severe).',
      defaultsTo: 'info',
    );

  final results = parser.parse(args);
  if (results['help'] as bool) {
    stdout.writeln(
      'fp_server: the FlutterPilot MCP server (stdio). An MCP '
      'client starts it; "flutterpilot mcp install" writes the config.\n\n'
      '${parser.usage}',
    );
    return;
  }
  final uri = results['uri'] as String?;
  final allowDestructive = results['allow-destructive'] as bool;
  final allowRemote = results['allow-remote'] as bool;
  final remoteToken = results['remote-token'] as String?;
  final projectRootArg = results['project-root'] as String?;
  final projectRoot = projectRootArg != null ? Directory(projectRootArg) : null;

  if (results['flow-guard'] as bool) {
    await serveFlowGuard(projectRoot ?? Directory.current);
    exit(0);
  }
  if (results['flow-workers'] case final String workers) {
    try {
      if (results['explore-seconds'] case final String seconds) {
        if (uri != null || results.rest.isNotEmpty) {
          throw const FormatException(
            'Explore only starts private headless apps.',
          );
        }
        exit(
          await runExplore(
            projectRoot ?? Directory.current,
            workers: int.parse(workers),
            seconds: int.parse(seconds),
            seed: int.parse(results['explore-seed'] as String),
            changed: results['explore-changed'] as bool,
            saveFlows: results['explore-save-flows'] as bool,
            scenario: results['explore-scenario'] as String?,
          ),
        );
      }
      if (results['flow-accept'] case final String id) {
        exit(
          await acceptFlowChange(
            projectRoot ?? Directory.current,
            id,
            results.rest.single,
            workers: int.parse(workers),
          ),
        );
      }
      exit(
        await runHeadlessFlows(
          projectRoot ?? Directory.current,
          int.parse(workers),
          results.rest,
        ),
      );
    } catch (e) {
      final explore = results['explore-seconds'] != null;
      stderr.writeln(
        '${explore ? "Exploration incomplete" : "Flow run failed"}: ${Redaction.text('$e')}',
      );
      exit(explore ? 2 : 1);
    }
  }

  // Configure structured logging — all output goes to stderr (stdout is MCP JSON-RPC).
  _setupLogging(results['log-level'] as String);

  if (uri == null) {
    stderr.writeln(
      'ℹ️ No --uri provided. FlutterPilot will auto-discover running Flutter debug sessions.',
    );
  }

  final server = FlutterPilotServer(
    vmServiceUri: uri,
    allowDestructive: allowDestructive,
    allowRemoteConnections: allowRemote,
    remoteAccessToken: remoteToken,
    projectRoot: projectRoot,
    staticTools: results['static-tools'] as bool,
    toolProfile: ToolProfile.byName(results['tools'] as String),
    callLog: results['call-log'] as bool,
    traceCalls: results['trace'] as bool,
    observer: results['observer'] as bool,
    reloadOnly: results['reload-only'] as bool,
    advertiseOutputSchemas: results['output-schemas'] as bool,
  );

  // Shut down on Ctrl-C, SIGTERM, or when the client closes stdin — without
  // the last one a client that just closes the pipe leaves the server running.
  var shuttingDown = false;
  Future<void> shutdown() async {
    if (shuttingDown) return;
    shuttingDown = true;
    logging.Logger('main').info('Shutting down FlutterPilot server...');
    await server.stop().timeout(const Duration(seconds: 5), onTimeout: () {});
    exit(0);
  }

  ProcessSignal.sigint.watch().listen((_) => shutdown());
  if (!Platform.isWindows) {
    ProcessSignal.sigterm.watch().listen((_) => shutdown());
  }
  server.server.server.onclose = shutdown;

  try {
    await server.start();
  } catch (e, st) {
    logging.Logger('main').severe('Error starting server', e, st);
    exit(1);
  }
}

void _setupLogging(String levelName) {
  final level = switch (levelName.toLowerCase()) {
    'fine' || 'debug' => logging.Level.FINE,
    'warning' || 'warn' => logging.Level.WARNING,
    'severe' || 'error' => logging.Level.SEVERE,
    _ => logging.Level.INFO,
  };
  logging.Logger.root.level = level;
  logging.Logger.root.onRecord.listen((record) {
    final time = record.time.toIso8601String().substring(11, 23);
    final msg =
        '[$time] ${record.level.name} [${record.loggerName}] ${record.message}';
    if (record.error != null) {
      stderr.writeln('$msg\n  ${record.error}');
      if (record.stackTrace != null) stderr.writeln('  ${record.stackTrace}');
    } else {
      stderr.writeln(msg);
    }
  });
}
