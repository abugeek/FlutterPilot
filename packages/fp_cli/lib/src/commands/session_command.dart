import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../session.dart';
import 'mcp_command.dart';
import 'smoke_command.dart';

/// Shell entry point for one long-lived FlutterPilot MCP process.
class SessionCommand extends Command<void> {
  @override
  String get name => 'session';

  @override
  String get description =>
      'Keep a private MCP connection across shell commands. Run start, status, '
      'call TOOL [JSON|-], plan FILE|-, fixture FILE|-, artifact ID or stop.';

  SessionCommand() {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        defaultsTo: '.',
        help: 'Flutter app folder.',
      )
      ..addOption(
        'name',
        defaultsTo: 'default',
        help: 'Session name within this project.',
      )
      ..addOption(
        'record-flow',
        help:
            'Append successful call/plan steps to flutterpilot/flows/NAME.json. Typing requires SDK approval. Use test data only.',
      )
      ..addOption('server', help: 'Server executable to use at start.')
      ..addOption('local', help: 'FlutterPilot checkout to use at start.')
      ..addOption('uri', help: 'Local Flutter VM service URI to use at start.')
      ..addFlag(
        'observer',
        negatable: false,
        help: 'Start a read-only session.',
      )
      ..addFlag(
        'trace',
        negatable: false,
        help: 'Collect stage timings for fp stats.',
      )
      ..addFlag(
        'call-log',
        defaultsTo: true,
        help: 'Log tool names, timings and sizes in the app.',
      )
      ..addFlag(
        'json',
        negatable: false,
        help: 'Emit one compact JSON response.',
      )
      ..addFlag('serve', negatable: false, hide: true);
  }

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args['serve'] as bool) {
      await _worker();
      return;
    }
    final json = args['json'] as bool;
    try {
      final result = await _dispatch();
      if (result['ok'] != true) exitCode = 1;
      if (json) {
        stdout.writeln(jsonEncode(result));
      } else if (result['path'] != null) {
        stdout.writeln(result['path']);
      } else {
        final writer = result['ok'] == true ? stdout : stderr;
        writer.writeln(result['text'] ?? jsonEncode(result));
        for (final artifact in (result['artifacts'] as List? ?? [])) {
          writer.writeln(
            'Artifact ${artifact['id']} (${artifact['bytes']} bytes). '
            'Use fp session --name=${args['name']} artifact -- ${artifact['id']}.',
          );
        }
      }
    } on UsageException {
      rethrow;
    } catch (error) {
      final message = switch (error) {
        FormatException() =>
          'Invalid JSON or artifact ID. Calls take an object and plans take an array of steps or an object containing steps.',
        StateError() => error.message,
        TimeoutException() =>
          'No response. Inspect session status before retrying.',
        SocketException() || HttpException() =>
          'Session unavailable. Check the app before restarting the session.',
        _ =>
          'Cannot access the session. Check the project, server and input paths.',
      };
      if (json) {
        stdout.writeln(jsonEncode({'ok': false, 'text': message}));
      } else {
        stderr.writeln(message);
      }
      exitCode = 1;
    }
  }

  Future<SessionJson> _dispatch() async {
    final args = argResults!;
    final rest = args.rest;
    final selected = args['name'] as String;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,48}$').hasMatch(selected)) {
      usageException(
        'Choose a short name with letters, digits, underscores or hyphens.',
      );
    }
    final project = Directory(
      args['project-root'] as String,
    ).resolveSymbolicLinksSync();
    final home = McpInstallCommand.homeDir;
    if (!p.isAbsolute(home)) {
      throw StateError(
        'Set FLUTTERPILOT_HOME to a private absolute directory.',
      );
    }
    final files = SessionFiles(project, selected, home);
    if (rest.isEmpty) usageException(description);
    if (rest.first != 'start' &&
        [
          'uri',
          'server',
          'observer',
          'local',
          'trace',
          'call-log',
        ].any(args.wasParsed)) {
      usageException(
        'Pass connection, observer and logging options to session start.',
      );
    }
    final record = args['record-flow'] as String?;
    if (record != null &&
        (!RegExp(r'^[a-z0-9_-]+$').hasMatch(record) ||
            !const {'call', 'plan'}.contains(rest.first))) {
      usageException('Use --record-flow lower_case_name with call or plan.');
    }
    Future<SessionJson> call(String tool, Map arguments) async {
      final steps = record == null ? null : recordingSteps(tool, arguments);
      final typing = steps?.any((s) => s['tool'] == 'enter_text') ?? false;
      // Use the same SDK approval for a single field as for a plan.
      final response = await files.request({
        'action': 'call',
        'tool': typing ? 'execute_action_chain' : tool,
        'arguments': typing ? {'steps': steps} : arguments,
      });
      if (steps != null && response['ok'] == true) {
        final verdict = response['result'];
        if (typing && !approvedRecording(verdict, steps.length)) {
          throw StateError(
            'Call ran. Nothing saved because the SDK did not approve all edits.',
          );
        }
        if ((tool == 'wait_for' &&
                (verdict is! Map || verdict['met'] != true)) ||
            (tool == 'execute_action_chain' &&
                (verdict is! Map ||
                    verdict['passed'] != true ||
                    verdict['completedSteps'] != steps.length))) {
          throw StateError('Call did not confirm all steps. Nothing recorded.');
        }
        try {
          appendFlowSteps(
            File(p.join(project, 'flutterpilot', 'flows', '$record.json')),
            steps,
          );
        } catch (_) {
          throw StateError(
            'Call succeeded but saving $record failed. Inspect the flow before retrying.',
          );
        }
      }
      return response;
    }

    switch (rest) {
      case ['start']:
        if (args['trace'] as bool && args['call-log'] == false) {
          usageException('--trace needs call logging. Omit --no-call-log.');
        }
        if (!File(p.join(project, 'pubspec.yaml')).existsSync()) {
          usageException('Select a Flutter project with -p.');
        }
        final server = await SmokeCommand.serverCommand(
          project,
          executable: args['server'] as String?,
          local: args['local'] as String?,
        );
        return _start({
          'name': selected,
          'project': project,
          'home': home,
          'executable': server.executable,
          'cwd': server.workingDirectory,
          'args': [
            ...server.args,
            if (args['uri'] case final String uri) ...['--uri', uri],
            if (args['observer'] as bool) '--observer',
            if (args['trace'] as bool) '--trace',
            if (args['call-log'] == false) '--no-call-log',
          ],
          'observer': args['observer'],
        });
      case ['stop'] || ['status']:
        return files.request({'action': rest.first});
      case ['artifact', final id]:
        final f = files.artifact(id);
        if (!f.existsSync()) {
          throw StateError('No such artifact for this session.');
        }
        return {'ok': true, 'path': f.absolute.path, 'bytes': f.lengthSync()};
      case ['call', final tool, ...final input] when input.length <= 1:
        final arguments = input.isEmpty
            ? <String, dynamic>{}
            : await _input(input.single);
        if (arguments is! SessionJson) throw const FormatException();
        return call(tool, arguments);
      case ['fixture', final path]:
        return files.request({
          'action': 'fixture',
          'fixture': await _input(path, file: true),
        });
      case ['plan', final path]:
        final plan = await _input(path, file: true);
        final arguments = plan is List ? {'steps': plan} : plan;
        if (arguments is! Map || arguments['steps'] is! List) {
          throw const FormatException();
        }
        return call('execute_action_chain', arguments);
      default:
        usageException(description);
    }
  }

  Future<Object?> _input(String source, {bool file = false}) async {
    if (source != '-' && !file) return jsonDecode(source);
    final data = <int>[];
    await for (final chunk in source == '-' ? stdin : File(source).openRead()) {
      if (data.length + chunk.length > sessionInputLimit) {
        throw StateError('Input exceeds 1 MiB.');
      }
      data.addAll(chunk);
    }
    return jsonDecode(utf8.decode(data));
  }

  /// Pass configuration through a private pipe. The worker owns the lock
  /// until the session stops and only prints a single readiness frame.
  Future<SessionJson> _start(SessionJson config) async {
    final script = Platform.script.toFilePath();
    final process = await Process.start(Platform.resolvedExecutable, [
      if (!p.equals(script, Platform.resolvedExecutable)) script,
      'session',
      '--serve',
    ], mode: ProcessStartMode.detachedWithStdio);
    final errors = process.stderr.listen((_) {});
    try {
      process.stdin.writeln(jsonEncode(config));
      await process.stdin.close();
      final ready = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 125));
      return jsonDecode(ready) as SessionJson;
    } on TimeoutException {
      process.kill();
      rethrow;
    } finally {
      await errors.cancel();
    }
  }

  Future<void> _worker() async {
    var announced = false;
    try {
      final config =
          jsonDecode(stdin.readLineSync(encoding: utf8)!) as SessionJson;
      final files = SessionFiles(
        config['project'],
        config['name'],
        config['home'],
      );
      await files.serve(config, (ready) {
        stdout.writeln(jsonEncode(ready));
        announced = true;
      });
    } catch (e) {
      if (!announced) {
        stdout.writeln(
          jsonEncode({
            'ok': false,
            'text': e is StateError
                ? e.message
                : 'Could not start the session. Verify the server executable and permissions.',
          }),
        );
      }
    }
  }
}

/// Old SDKs, mixed batches and incomplete responses fail closed.
bool approvedRecording(Object? verdict, int count) =>
    verdict is Map &&
    verdict['recordableText'] == true &&
    verdict['passed'] == true &&
    verdict['completedSteps'] == count &&
    verdict['totalSteps'] == count;

// Session arguments are saved locally, before MCP output redaction.
// Reject recognizable credentials even in route queries and mock bodies.
final _credential = RegExp(
  r'\b(bearer|basic|token)\s+\S+|\beyJ[\w-]+\.[\w-]+\.[\w-]+|'
  r"""(passw(or)?d|passcode|passphrase|pwd|secret|token|api[_-]?key|"""
  r"""access[_-]?key|private[_-]?key|authorization|cookie|session[_-]?id|"""
  r"""credential|jwt|\b(pin|otp|cvv|cvc))["']?\s*[:=]""",
  caseSensitive: false,
);

/// Refuse unsupported step shapes before dispatch.
List recordingSteps(String tool, Map arguments) {
  final steps = tool == 'execute_action_chain'
      ? (arguments.length == 1 ? arguments['steps'] : null)
      : [
          {'tool': tool, 'arguments': arguments},
        ];
  if (steps is! List || steps.isEmpty) {
    throw StateError(
      'Record a plain list of steps without rows or export options.',
    );
  }
  for (final step in steps) {
    if (step is! Map ||
        step.keys.any((k) => k != 'tool' && k != 'arguments') ||
        !const {
          'tap_widget',
          'enter_text',
          'press_key',
          'scroll_into_view',
          'gesture_widget',
          'toggle_checkbox',
          'navigate_to',
          'assert_widget',
          'wait_for',
          'mock_http_response',
          'mock_platform_channel',
          'simulate_network',
          'set_app_settings',
        }.contains(step['tool']) ||
        step['arguments'] is! Map) {
      throw StateError('Record simple chain steps without forms.');
    }
    final a = step['arguments'] as Map;
    if (_credential.hasMatch('$a')) {
      throw StateError(
        'Use synthetic data without credentials in recorded flows.',
      );
    }
    if (a['screenshot'] == true ||
        a.containsKey('ref') ||
        a.containsKey('mark') ||
        RegExp(
          r'^(?:#|mark:?)\d+$',
          caseSensitive: false,
        ).hasMatch('${a['key']}') ||
        step['tool'] == 'enter_text' &&
            (a['text'] is! String ||
                a.keys.any((k) => k != 'key' && k != 'text')) ||
        step['tool'] == 'press_key' &&
            (a.length != 1 ||
                !const {'enter', 'tab', 'escape', 'back'}.contains(a['key']))) {
      throw StateError(
        'Use stable selectors, simple enter_text and named control keys.',
      );
    }
  }
  return steps;
}

/// Append only at explicit request. Keep a hand-edited clock and scenario.
void appendFlowSteps(File file, List steps) {
  final existing = file.existsSync() ? jsonDecode(file.readAsStringSync()) : [];
  final plan = existing is List ? {'steps': existing} : existing as Map;
  (plan['steps'] as List).addAll(steps);
  file.parent.createSync(recursive: true);
  final temp = File('${file.path}.$pid.tmp');
  try {
    temp.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(plan)}\n',
    );
    temp.renameSync(file.path);
  } finally {
    if (temp.existsSync()) temp.deleteSync();
  }
}
