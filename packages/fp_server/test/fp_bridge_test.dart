import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const _fake = r"""
import 'dart:io';
import 'dart:convert';
Future<void> main() async {
  var waiting=0;
  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())){
    final m=jsonDecode(line);
    if(m['id']==null)continue;
    final params=m['params'];
    if(m['method']=='initialize' && params['protocolVersion']!='2025-11-25')exit(2);
    if(params['name']=='wait'){
      File('waiting').writeAsStringSync('${++waiting}');
      if(waiting==8)Timer(const Duration(milliseconds:800),()=>exit(0));
      continue;
    }
    if(params['name']=='quit')exit(0);
    stdout.writeln(jsonEncode({'jsonrpc':'2.0','id':m['id'],'result':{
      'content':[{'type':'image','mimeType':'image/png','data':'AQID'}],
    }}));
  }
}
""";
void main() {
  late Directory folder;
  late int port;
  late HttpClient http;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('fp_bridge_test');
    File('tool/fp_bridge.dart').copySync('${folder.path}/bridge.dart');
    File(
      '${folder.path}/server.dart',
    ).writeAsStringSync("import 'dart:async';\n$_fake");
    http = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() {
      http.close(force: true);
      folder.deleteSync(recursive: true);
    });
  });

  Future<Process> start() async {
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['bridge.dart', 'server.dart'],
      workingDirectory: folder.path,
      environment: {
        'FP_SERVER': Platform.resolvedExecutable,
        'FP_BRIDGE_PORT': '0',
      },
    );
    addTearDown(() async {
      process.kill();
      await process.exitCode;
    });
    final errors = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(errors.write);
    final ready = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first;
    expect(ready, startsWith('bridge ready on :'), reason: errors.toString());
    port = int.parse(ready.split(':').last);
    return process;
  }

  Future<String> post(
    String body, {
    int code = 200,
    bool browser = false,
  }) async {
    final req = await http.post('127.0.0.1', port, '/');
    if (browser) req.headers.set('origin', 'http://localhost');
    req.write(body);
    final result = await req.close().timeout(const Duration(seconds: 5));
    final text = await utf8.decodeStream(result);
    expect(result.statusCode, code, reason: text);
    return text;
  }

  test(
    'bridge rejects malformed requests and browsers, isolates images, reports child exit',
    () async {
      final paths = <String>{};
      for (var i = 0; i < 2; i++) {
        final process = await start();
        await post('[]', code: 400);
        await post('{"name":3}', code: 400);
        await post('{"name":"sample","arguments":[]}', code: 400);
        await post('{"name":"sample"}', code: 403, browser: true);
        final output = await post('{"name":"sample"}');
        final path = RegExp(
          r'\[image saved: (.+)\]',
        ).firstMatch(output)!.group(1)!;
        expect(File(path).readAsBytesSync(), [1, 2, 3]);
        expect(paths.add(path), isTrue);
        expect(await post('{"name":"quit"}'), contains('Server exited'));
        expect(await process.exitCode.timeout(const Duration(seconds: 5)), 0);
      }
    },
  );

  test(
    'full bridge refuses excess work before dispatch and drains on exit',
    () async {
      final process = await start();
      final waiting = File('${folder.path}/waiting');
      final pending = Future.wait([
        for (var i = 0; i < 8; i++) post('{"name":"wait"}'),
      ]);
      for (var i = 0; i < 100; i++) {
        if (waiting.existsSync() && waiting.readAsStringSync() == '8') break;
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      await post('{"name":"quit"}', code: 503);
      expect(await pending, everyElement(contains('Server exited')));
      expect(await process.exitCode.timeout(const Duration(seconds: 5)), 0);
    },
  );
}
