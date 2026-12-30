import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/session.dart';
import 'package:flutterpilot_cli/src/smoke.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _fake = r"""
import 'dart:io';
import 'dart:convert';
Future<void> main(List<String> args) async {
  var calls = 0;
  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    final request=jsonDecode(line);
    final method=request['method'];
    if(method=='notifications/cancelled')continue;
    if(request['id']==null) continue;
    final params=request['params'];
    final name=params['name'];
    if(name=='quit')exit(0);
    if(name=='stall')continue;
    final text=name=='report' ? 'a'*5000 : 'summary';
    final result=method=='initialize'?{'protocolVersion':'2025-11-25'}:{
      'isError':name=='fail',
      'content':[
        {'type':'text','text':text},
        if(name=='report'){'type':'image','data':'AQID','mimeType':'image/png'},
      ],
      'structuredContent':{
        'name':name,'calls':++calls,'observer':args.contains('--observer'),'trace':args.contains('--trace'),
        'args':params['arguments'],'text':text,
      }
    };
    stdout.writeln(jsonEncode({'jsonrpc':'2.0','id':request['id'],'result':result}));
  }
}
""";

void main() {
  late Directory workspace;
  late File fake;
  late String root;
  late SessionFiles files;
  // Compiled once: every `run` below would otherwise compile the CLI again,
  // which timed out on CI's Windows runner.
  late Directory build;
  late String cli;
  setUpAll(() async {
    build = Directory.systemTemp.createTempSync('fp cli ');
    cli = p.join(build.path, 'fp.dill');
    final result = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'kernel',
      'bin/fp.dart',
      '-o',
      cli,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
  });
  tearDownAll(() => build.deleteSync(recursive: true));
  setUp(() {
    workspace = Directory.systemTemp.createTempSync('fp session ');
    root = workspace.resolveSymbolicLinksSync();
    files = SessionFiles(root, 'probe', root);
    File(p.join(root, 'pubspec.yaml')).writeAsStringSync('name: fixture\n');
    fake = File(p.join(root, 'packages', 'fp_server', 'bin', 'fp_server.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(_fake);
    File(
      p.join(root, 'packages', 'fp_server', 'pubspec.yaml'),
    ).writeAsStringSync('name: fake_server\nenvironment:\n  sdk: ^3.11.0\n');
    addTearDown(() async {
      try {
        await files.request({'action': 'stop'});
      } catch (_) {}
      for (var i = 0; i < 60; i++) {
        try {
          workspace.deleteSync(recursive: true);
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      workspace.deleteSync(recursive: true);
    });
  });

  Future<Map> run(List<String> args, {bool success = true}) async {
    final result = await Process.run(
      Platform.resolvedExecutable,
      [cli, 'session', '--name', 'probe', '-p', root, '--json', ...args],
      environment: {'FLUTTERPILOT_HOME': root},
    );
    expect(
      result.exitCode,
      success ? 0 : 1,
      reason: '${result.stderr}\n${result.stdout}',
    );
    final output = jsonDecode(result.stdout as String) as Map;
    expect(output['ok'], success);
    expect(output, isNot(contains('token')));
    return output;
  }

  test(
    'named CLI reuses one child, forwards plans and preserves failures and evidence',
    () async {
      final start = ['start', '--local', root, '--observer', '--trace'];
      expect((await run(start))['started'], isTrue);
      expect(
        (await run(start, success: false))['text'],
        contains('already running'),
      );
      final status = await run(['status']);
      expect(status['result']['observer'], isTrue);
      expect(status['result']['trace'], isTrue);
      expect(status['result']['name'], 'get_app_summary');
      expect(status['result']['calls'], 1);
      expect(status, isNot(contains('text')));
      expect(status['result'], isNot(contains('text')));
      final plan = {
        'steps': [
          {
            'tool': 'assert_widget',
            'arguments': {'text': 'Hello, Sam'},
          },
        ],
        'rows': [
          {'amount': 1},
        ],
      };
      final path = p.join(root, 'plan.json');
      File(path).writeAsStringSync(jsonEncode(plan));
      final result = await run(['plan', path]);
      expect(result['result']['calls'], 2);
      expect(result['result']['name'], 'execute_action_chain');
      expect(result['result']['args'], plan);
      await run(['call', 'fail'], success: false);
      await run(['call', 'bad', '[]'], success: false);
      final report = await run(['call', 'report']);
      expect((report['text'] as String).length, lessThan(600));
      final artifacts = report['artifacts'] as List;
      expect(artifacts, hasLength(2));
      expect(
        artifacts.map((a) => a['id']),
        everyElement(isNot(startsWith('-'))),
      );
      // Sessions started by earlier versions can have such an ID.
      const old = '-0ILFnB2HcAP9UEm.png';
      files.artifact(old).writeAsBytesSync([4, 5, 6]);
      final previous = await run(['artifact', '--', old]);
      expect(File(previous['path']).readAsBytesSync(), [4, 5, 6]);
      final image = await run(['artifact', artifacts.first['id']]);
      expect(File(image['path']).readAsBytesSync(), [1, 2, 3]);
      expect(
        jsonDecode(
          files.artifact(artifacts.last['id']).readAsStringSync(),
        )['text'],
        'a' * 5000,
      );
      await run(['artifact', '../endpoint.json'], success: false);
      expect((await run(['stop']))['stopped'], isTrue);
      await run(['status'], success: false);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'loopback endpoint requires the private credential and rejects browsers',
    () async {
      final ready = Completer<void>();
      final worker = files.serve({
        'executable': Platform.resolvedExecutable,
        'args': [fake.path],
        'observer': false,
      }, (_) => ready.complete());
      await ready.future;
      final endpoint = File(p.join(files.directory.path, 'endpoint.json'));
      final info = jsonDecode(endpoint.readAsStringSync());
      final client = HttpClient();
      try {
        for (final origin in [false, true]) {
          final req = await client.post('127.0.0.1', info['port'], '/');
          if (origin) {
            req.headers.set('origin', 'http://localhost');
            req.headers.set('authorization', 'Bearer ${info['token']}');
          }
          req.write('{"action":"stop"}');
          final response = await req.close();
          expect(response.statusCode, HttpStatus.forbidden);
          await response.drain();
        }
        expect((await files.request({'action': 'status'}))['ok'], isTrue);
      } finally {
        client.close(force: true);
        await files.request({'action': 'stop'});
        await worker;
      }
      expect(endpoint.existsSync(), isFalse);
    },
  );

  test(
    'timed out calls are forgotten and child exit releases callers',
    () async {
      final client = await McpSession.start(Platform.resolvedExecutable, [
        fake.path,
      ]);
      addTearDown(client.close);
      final slow = await client.call(
        'stall',
        {},
        timeout: const Duration(milliseconds: 50),
      );
      expect(slow.isError, isTrue);
      expect((await client.call('ok', {})).isError, isFalse);
      final pending = client.call('stall', {});
      final quit = client.call('quit', {});
      final answers = await Future.wait([
        pending,
        quit,
      ]).timeout(const Duration(seconds: 5));
      expect(
        answers.every((a) => a.isError && a.text.contains('exited')),
        isTrue,
      );
    },
  );
}
