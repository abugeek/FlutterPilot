import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'fixture.dart';
import 'feature_probe.dart';
import 'smoke.dart';

typedef SessionJson = Map<String, dynamic>;

const sessionInputLimit = 1024 * 1024;

String _nonce(int length) {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(length, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

/// Each user, project and name gets a distinct endpoint. The project hash is
/// only a filename shortcut. Check the exact resolved project before use.
class SessionFiles {
  final String project;
  final String name;
  final Directory directory;
  SessionFiles(this.project, this.name, String home)
    : directory = Directory(
        p.join(home, 'sessions', '${_projectId(project)}-$name'),
      );

  static String _projectId(String path) {
    var hash = 2166136261;
    for (final byte in utf8.encode(path)) {
      hash = ((hash ^ byte) * 16777619) & 0xffffffff;
    }
    return hash.toRadixString(16);
  }

  File get _address => File(p.join(directory.path, 'endpoint.json'));
  File get _lock => File(p.join(directory.path, 'owner.lock'));

  Future<RandomAccessFile> acquire() async {
    directory.createSync(recursive: true);
    if (FileSystemEntity.isLinkSync(directory.path)) {
      throw StateError('Refusing a linked session directory.');
    }
    // On Windows inherit the private user profile's ACL. On POSIX restrict
    // access before storing any token or application data.
    if (!Platform.isWindows &&
        (await Process.run('chmod', [
              '700',
              directory.absolute.path,
            ])).exitCode !=
            0) {
      throw StateError('Cannot secure the session directory.');
    }
    final lock = _lock.openSync(mode: FileMode.append);
    try {
      lock.lockSync();
    } on FileSystemException {
      lock.closeSync();
      throw StateError(
        'Session is already running. Use status or choose another --name.',
      );
    }
    return lock;
  }

  Future<SessionJson> request(SessionJson body) async {
    if (!_address.existsSync()) {
      throw StateError('No session. Run fp session start first.');
    }
    final info = jsonDecode(_address.readAsStringSync()) as SessionJson;
    if (info['project'] != project || info['name'] != name) {
      throw StateError('Session belongs to a different project or name.');
    }
    // A killed worker can leave a stale address whose port has been reused.
    // Check the worker's lease before transmitting credentials or inputs.
    if (info['owner'] != pid) {
      final lease = _lock.openSync();
      try {
        lease.lockSync(FileLock.shared);
        throw StateError('Session ended. Check the app before starting again.');
      } on FileSystemException {
        // The live worker holds an exclusive lock.
      } finally {
        lease.closeSync();
      }
    }
    // The metadata never specifies a host. Never send local credentials
    // through a proxy, redirect or non-loopback interface.
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3)
      ..findProxy = (_) => 'DIRECT';
    try {
      final req = await http.post('127.0.0.1', info['port'] as int, '/');
      req.followRedirects = false;
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${info['token']}',
      );
      req.add(utf8.encode(jsonEncode(body)));
      final response = await req.close().timeout(
        Duration(
          minutes: const {'fixture', 'feature'}.contains(body['action'])
              ? 30
              : 6,
        ),
      );
      final text = await utf8
          .decodeStream(response)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        throw StateError(
          'Session refused the request (HTTP ${response.statusCode}).',
        );
      }
      return jsonDecode(text) as SessionJson;
    } finally {
      http.close(force: true);
    }
  }

  File artifact(String id) {
    if (!RegExp(r'^[A-Za-z0-9_-]{16}\.(png|json)$').hasMatch(id)) {
      throw const FormatException('Invalid artifact ID.');
    }
    return File(p.join(directory.path, id));
  }

  SessionJson _store(List<int> data, String suffix) {
    // A leading dash turns a positional artifact ID into a CLI option.
    var id = '${_nonce(12)}.$suffix';
    while (id.startsWith('-')) {
      id = '${_nonce(12)}.$suffix';
    }
    artifact(id).writeAsBytesSync(data);
    return {'id': id, 'bytes': data.length};
  }

  SessionJson _compact(McpAnswer result, {required bool status}) {
    final facts = {...?result.structured}..remove('text');
    final shortStatus = status && facts.isNotEmpty && !result.isError;
    final text = shortStatus ? '' : result.text;
    final factLength = jsonEncode(facts).length;
    final long = text.length + factLength > 4096;
    final artifacts = [
      for (final image in result.images) _store(image, 'png'),
      if (long)
        _store(
          utf8.encode(jsonEncode({'text': text, 'result': facts})),
          'json',
        ),
    ];
    return {
      'ok': !result.isError,
      if (text.isNotEmpty)
        'text': long && text.length > 512 ? '${text.substring(0, 512)}…' : text,
      if (facts.isNotEmpty && (!long || factLength <= 2048)) 'result': facts,
      if (artifacts.isNotEmpty) 'artifacts': artifacts,
    };
  }

  /// A single MCP child owns the connection for the lifetime of this
  /// session. No arbitrary JSON-RPC forwarding or per-call permission flags.
  Future<void> serve(
    SessionJson config,
    void Function(SessionJson) ready,
  ) async {
    final lock = await acquire();
    McpSession? session;
    HttpServer? http;
    try {
      if (_address.existsSync()) _address.deleteSync();
      final mcp = session = await McpSession.start(
        config['executable'] as String,
        (config['args'] as List).cast<String>(),
        workingDirectory: config['cwd'] as String?,
        clientName: 'flutterpilot-session',
      );
      final endpoint = http = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final token = _nonce(32);
      final stop = Completer<void>();
      var busy = false;
      var active = 0;
      void finish() {
        if (!stop.isCompleted) stop.complete();
      }

      final info = {'name': name, 'observer': config['observer']};
      Future<void> handle(HttpRequest req) async {
        final response = req.response..persistentConnection = false;
        try {
          if (req.method != 'POST' ||
              req.uri.path != '/' ||
              req.headers['origin'] != null ||
              req.headers['sec-fetch-mode'] != null ||
              req.headers.value(HttpHeaders.hostHeader) !=
                  '127.0.0.1:${endpoint.port}' ||
              req.headers.value(HttpHeaders.authorizationHeader) !=
                  'Bearer $token') {
            response.statusCode = HttpStatus.forbidden;
            return;
          }
          final bytes = BytesBuilder(copy: false);
          await for (final part in req.timeout(const Duration(seconds: 10))) {
            if (bytes.length + part.length > sessionInputLimit) {
              response.statusCode = HttpStatus.requestEntityTooLarge;
              return;
            }
            bytes.add(part);
          }
          final request = jsonDecode(utf8.decode(bytes.takeBytes()));
          response.headers.contentType = ContentType.json;
          if (busy || stop.isCompleted) {
            response.write(
              jsonEncode({
                'ok': false,
                'text': 'Session busy. Request not sent.',
              }),
            );
          } else if (request is Map && request['action'] == 'stop') {
            response.write(jsonEncode({'ok': true, ...info, 'stopped': true}));
            finish();
          } else if (request is Map &&
              (request['action'] == 'status' ||
                  request['action'] == 'fixture' ||
                  request['action'] == 'feature' ||
                  request['action'] == 'design' ||
                  (request['action'] == 'call' &&
                      request['tool'] is String &&
                      request['arguments'] is SessionJson))) {
            busy = true;
            try {
              final status = request['action'] == 'status';
              final watch = Stopwatch()..start();
              if (request['action'] == 'design') {
                final result = config['observer'] == true
                    ? {
                        'ok': false,
                        'reason': 'Use a writer session for design references.',
                      }
                    : await captureDesign(mcp.call);
                response.write(jsonEncode(result));
                return;
              }
              if (request['action'] == 'feature') {
                if (config['observer'] == true ||
                    request['plan'] is! SessionJson) {
                  response.write(
                    jsonEncode({
                      'ok': false,
                      'text':
                          'Feature checks need a writer session and a plan.',
                    }),
                  );
                  return;
                }
                final plan = FeaturePlan(request['plan']);
                SessionJson projectAnswer(McpAnswer answer) => {
                  'ok': !answer.isError,
                  'text': answer.text,
                  'result': answer.structured,
                  if (answer.images.isNotEmpty)
                    'artifacts': [
                      for (final bytes in answer.images) _store(bytes, 'png'),
                    ],
                };
                final result = request['restart'] == true
                    ? await restartFeature(
                        plan,
                        learn: request['learn'] == true,
                        call: (tool, args) => tool == 'launch_app'
                            ? mcp.call(
                                tool,
                                args,
                                timeout: const Duration(minutes: 11),
                              )
                            : mcp.call(tool, args),
                        tools: mcp.tools,
                        project: projectAnswer,
                        root: project,
                        instance: request['expectedInstance'] as String,
                        device: request['expectedDevice'] as String,
                        restartDevice: request['restartDevice'] as String,
                      )
                    : await probeFeature(
                        plan,
                        projectRoot: project,
                        prepare: request['prepare'] == true,
                        inspectScreen: request['inspectScreen'] == true,
                        inspectOpening: request['inspectOpening'] == true,
                        learn: request['learn'] == true,
                        expectedInstance:
                            request['expectedInstance'] as String?,
                        expectedDevice: request['expectedDevice'] as String?,
                        reload: request['reload'] == true,
                        reopen: request['reopen'] == null
                            ? null
                            : FeatureReopen(request['reopen'] as SessionJson),
                        call: mcp.call,
                        tools: mcp.tools,
                        project: projectAnswer,
                      );
                response.write(
                  jsonEncode({
                    ...info,
                    'ok': true,
                    'result': result,
                    'ms': watch.elapsedMilliseconds,
                  }),
                );
                return;
              }
              if (request['expectedInstance'] != null) {
                final pin = await mcp.call('list_connected_devices', {
                  'writer': 'status',
                });
                if (pin.isError ||
                    pin.structured?['instance'] !=
                        request['expectedInstance'] ||
                    pin.structured?['device'] != request['expectedDevice'] ||
                    pin.structured?['writer'] != 'writer') {
                  response.write(
                    jsonEncode({
                      'ok': false,
                      'text': 'Target changed. No action sent.',
                    }),
                  );
                  return;
                }
              }
              final answer = request['action'] == 'fixture'
                  ? (config['observer'] == true
                        ? McpAnswer(
                            true,
                            'Fixtures require a writer session.',
                            [],
                          )
                        : await runFixture(
                            request['fixture'],
                            call: mcp.call,
                            tools: mcp.tools,
                          ))
                  : await mcp.call(
                      status ? 'get_app_summary' : request['tool'] as String,
                      status ? {} : request['arguments'] as SessionJson,
                      timeout: const Duration(minutes: 5),
                    );
              response.write(
                jsonEncode({
                  ...info,
                  'ms': watch.elapsedMilliseconds,
                  ..._compact(answer, status: status),
                }),
              );
            } finally {
              busy = false;
            }
          } else {
            response.statusCode = HttpStatus.badRequest;
          }
        } on FormatException {
          response.statusCode = HttpStatus.badRequest;
        } catch (_) {
          response.statusCode = HttpStatus.internalServerError;
        } finally {
          await response.close();
        }
      }

      endpoint.listen(
        (req) {
          if (active >= 8) {
            req.response.statusCode = HttpStatus.serviceUnavailable;
            unawaited(req.response.close().catchError((_) {}));
            return;
          }
          active++;
          unawaited(
            handle(req).catchError((_) {}).whenComplete(() => active--),
          );
        },
        onDone: finish,
        onError: (_) => finish(),
      );
      final tmp = File('${_address.path}.tmp');
      tmp.writeAsStringSync(
        jsonEncode({
          'port': endpoint.port,
          'owner': pid,
          'token': token,
          'project': project,
          ...info,
        }),
        flush: true,
      );
      tmp.renameSync(_address.path);
      ready({'ok': true, ...info, 'started': true});
      await Future.any([stop.future, mcp.disconnected]);
    } finally {
      try {
        if (_address.existsSync()) _address.deleteSync();
        if (http != null) {
          try {
            await http.close().timeout(const Duration(seconds: 3));
          } on TimeoutException {
            await http.close(force: true);
          }
        }
      } finally {
        try {
          await session?.close();
        } finally {
          lock.closeSync();
        }
      }
    }
  }
}
