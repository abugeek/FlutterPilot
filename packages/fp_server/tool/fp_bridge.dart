// Drive FlutterPilot from a shell, the way an MCP client would.
//
// Holds one MCP stdio session to the server and exposes it on localhost:8765
// (FP_BRIDGE_PORT to change):
//   dart run tool/fp_bridge.dart -p /path/to/app [--allow-destructive]
//   curl -s localhost:8765 -d '{"name":"get_app_summary","arguments":{}}'
//   curl -s localhost:8765 -d '{"method":"resources/list"}'
//   curl -s localhost:8765 -d '{"method":"resources/read","params":{"uri":"flutterpilot://devices"}}'
//   curl -s localhost:8765 -d '{"method":"prompts/get","params":{"name":"debug_layout_overflow"}}'
// A body with "method" is forwarded as an arbitrary JSON-RPC request; a body
// with "name" calls a tool (with __list/__resources/__prompts shortcuts).
// Images are saved to tool/.fp/shots/<run>/; every call is appended to
// tool/.fp/calls.jsonl (tool, ms, isError, chars) to measure latency/size.
// A result's structuredContent, when it has one, is printed after the text.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

Future<void> main(List<String> args) async {
  final tool = File(Platform.script.toFilePath()).parent.path;
  final here = Directory('$tool/.fp')..createSync(recursive: true);
  // FP_SERVER=<compiled fp_server> runs that build instead (on macOS it
  // launches apps through FlutterPilot.app, as an MCP client's server does).
  final exe = Platform.environment['FP_SERVER'];
  final server = exe == null
      ? await Process.start('dart', [
          'run',
          '$tool/../bin/fp_server.dart',
          ...args,
        ])
      : await Process.start(exe, args);
  final log = File('${here.path}/server.log').openWrite();
  final logged = log.addStream(server.stderr);
  final pending = <int, Completer<Map>>{};
  var exited = false;
  HttpServer? listener;
  void disconnected() {
    if (exited) return;
    exited = true;
    for (final reply in pending.values) {
      reply.complete({
        'error': 'Server exited. Check the app before retrying.',
      });
    }
    pending.clear();
    // Finish the current HTTP responses before releasing the port.
    unawaited(listener?.close());
  }

  server.exitCode.then((_) => disconnected());
  server.stdin.done.catchError((_) => disconnected());
  server.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (l) {
          try {
            final m = jsonDecode(l) as Map;
            pending.remove(m['id'])?.complete(m);
          } catch (_) {}
        },
        onError: (_) => disconnected(),
        onDone: disconnected,
      );
  var id = 0;
  Future<Map> rpc(String method, Map params) async {
    if (exited) return {'error': 'Server exited.'};
    final requestId = ++id;
    final c = pending[requestId] = Completer<Map>();
    try {
      server.stdin.writeln(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': requestId,
          'method': method,
          'params': params,
        }),
      );
      return await c.future.timeout(
        const Duration(minutes: 5),
        onTimeout: () {
          server.stdin.writeln(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'notifications/cancelled',
              'params': {'requestId': requestId, 'reason': 'bridge deadline'},
            }),
          );
          return {'error': 'Timeout. Check the app before retrying.'};
        },
      );
    } finally {
      pending.remove(requestId);
    }
  }

  final init = await rpc('initialize', {
    'protocolVersion': '2025-11-25',
    'capabilities': {},
    'clientInfo': {'name': 'fp-bridge', 'version': '1'},
  });
  if (init['result'] is! Map || exited) {
    server.kill();
    throw StateError('Cannot initialize the FlutterPilot server.');
  }
  server.stdin.writeln(
    jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
  );
  final shots = (Directory(
    '${here.path}/shots',
  )..createSync(recursive: true)).createTempSync('run-');
  final calls = File('${here.path}/calls.jsonl');
  var shot = 0;

  // FP_BRIDGE_PORT when 8765 is taken (another session's bridge).
  final port =
      int.tryParse(Platform.environment['FP_BRIDGE_PORT'] ?? '') ?? 8765;
  final HttpServer http;
  try {
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  } catch (_) {
    server.kill();
    rethrow;
  }
  listener = http;
  if (exited) {
    await http.close(force: true);
    return;
  }
  print('bridge ready on :${http.port}');
  Future<void> handle(HttpRequest req) async {
    // Any web page can POST to localhost: browsers say where they come from
    // (Origin, Sec-Fetch-*), curl and scripts don't. Refuse browsers, so a
    // page can't drive the app (security review).
    if (req.method != 'POST' ||
        req.headers['origin'] != null ||
        req.headers['sec-fetch-mode'] != null ||
        !{
          'localhost:${http.port}',
          '127.0.0.1:${http.port}',
        }.contains(req.headers.value('host')?.toLowerCase())) {
      req.response
        ..statusCode = HttpStatus.forbidden
        ..write('fp_bridge takes requests from local scripts, not browsers.\n');
      await req.response.close();
      return;
    }
    final Map body;
    try {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in req.timeout(const Duration(seconds: 10))) {
        if (bytes.length + chunk.length > 1024 * 1024) {
          req.response.statusCode = HttpStatus.requestEntityTooLarge;
          await req.response.close();
          return;
        }
        bytes.add(chunk);
      }
      final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      const selectors = ['method', 'name', 'uri', 'prompt'];
      if (decoded is! Map ||
          selectors.where(decoded.containsKey).length != 1 ||
          !selectors.any((k) => decoded[k] is String) ||
          decoded['params'] != null && decoded['params'] is! Map ||
          decoded['arguments'] != null && decoded['arguments'] is! Map) {
        throw const FormatException();
      }
      body = decoded;
    } on FormatException {
      req.response
        ..statusCode = HttpStatus.badRequest
        ..write('POST {"name": "<tool>", "arguments": {...}}\n');
      await req.response.close();
      return;
    }
    final sw = Stopwatch()..start();
    final Map res;
    if (body.containsKey('method')) {
      res = await rpc(body['method'] as String, (body['params'] as Map?) ?? {});
    } else if (body['name'] == '__list' || body['name'] == 'tools/list') {
      res = await rpc('tools/list', {});
    } else if (body['name'] == '__resources' ||
        body['name'] == 'resources/list') {
      res = await rpc('resources/list', {});
    } else if (body['name'] == '__prompts' || body['name'] == 'prompts/list') {
      res = await rpc('prompts/list', {});
    } else if (body.containsKey('uri')) {
      res = await rpc('resources/read', {'uri': body['uri']});
    } else if (body.containsKey('prompt')) {
      res = await rpc('prompts/get', {
        'name': body['prompt'],
        'arguments': body['arguments'] ?? {},
      });
    } else {
      res = await rpc('tools/call', {
        'name': body['name'],
        'arguments': body['arguments'] ?? {},
      });
    }
    sw.stop();
    final out = StringBuffer();
    final result = res['result'] as Map?;
    if (res['error'] != null) out.writeln('RPC ERROR: ${res['error']}');

    final isSpecialQuery =
        body.containsKey('method') ||
        body['name'] == '__list' ||
        body['name'] == 'tools/list' ||
        body['name'] == '__resources' ||
        body['name'] == 'resources/list' ||
        body['name'] == '__prompts' ||
        body['name'] == 'prompts/list' ||
        body.containsKey('prompt');

    if (isSpecialQuery) {
      out.write(const JsonEncoder.withIndent('  ').convert(result ?? res));
    } else if (result?['contents'] != null) {
      for (final c in (result!['contents'] as List)) {
        if (c['text'] != null) {
          out.writeln(c['text']);
        } else if (c['blob'] != null) {
          out.writeln('[blob resource: ${c['uri']} (${c['mimeType']})]');
        }
      }
    } else {
      for (final c in (result?['content'] as List? ?? [])) {
        if (c['type'] == 'image') {
          final f = File('${shots.path}/${++shot}.png')
            ..writeAsBytesSync(base64.decode(c['data'] as String));
          out.writeln('[image saved: ${f.path}]');
        } else {
          out.writeln(c['text']);
        }
      }
      final structured = result?['structuredContent'];
      if (structured != null) {
        out.writeln('[structuredContent] ${jsonEncode(structured)}');
      }
    }
    final isError = res['error'] != null || result?['isError'] == true;
    calls.writeAsStringSync(
      '${jsonEncode({'tool': body['method'] ?? body['name'] ?? (body.containsKey('uri') ? 'resources/read' : 'prompts/get'), 'ms': sw.elapsedMilliseconds, 'isError': isError, 'chars': out.length})}\n',
      mode: FileMode.append,
    );
    req.response.write(
      '${isError ? '[isError] ' : ''}(${sw.elapsedMilliseconds}ms)\n$out',
    );
    await req.response.close();
  }

  var active = 0;
  await for (final req in http) {
    if (active >= 8) {
      req.response.statusCode = HttpStatus.serviceUnavailable;
      unawaited(req.response.close().catchError((_) {}));
      continue;
    }
    active++;
    unawaited(
      handle(req)
          .catchError((Object _) async {
            try {
              req.response.statusCode = HttpStatus.badGateway;
              await req.response.close();
            } catch (_) {
              // The HTTP caller disconnected.
            }
          })
          .whenComplete(() => active--),
    );
  }
  await logged;
  await log.close();
}
