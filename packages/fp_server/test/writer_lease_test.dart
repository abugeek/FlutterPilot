import 'dart:convert';
import 'dart:io';

import 'package:fp_server/src/writer_lease.dart';
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart' show VM, IsolateRef;

void main() {
  late Directory dir;
  final key = appInstanceKey(uri: 'ws://localhost:7070/secret=/ws');
  setUp(() {
    dir = Directory.systemTemp.createTempSync('fp-lock-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
  });

  test(
    'one service owns one lock despite clock jitter or a new UI isolate',
    () {
      VM vm(int stamp, String service, String ui) => VM(
        pid: 100,
        startTime: stamp,
        operatingSystem: 'windows',
        isolates: [IsolateRef(id: ui, name: 'main')],
        systemIsolates: [IsolateRef(id: service, name: 'vm-service')],
      );
      final a = vmInstanceKey(vm(999, 'isolates/10', 'a'), 'ws://localhost:1/');
      final b = vmInstanceKey(
        vm(1000, 'isolates/10', 'b'),
        'ws://localhost:2/',
      );
      final c = vmInstanceKey(vm(999, 'isolates/20', 'c'), 'ws://localhost:1/');
      expect(a, b);
      expect(a, isNot(c));
      expect(a, matches(RegExp(r'^[a-f0-9]{64}$')));
    },
  );

  test('identity is independent of forwarded port, alias or auth code', () {
    expect(key, appInstanceKey(uri: 'http://127.0.0.1:7070/different=/'));
    final a = appInstanceKey(
      uri: 'ws://localhost:7070/private/ws',
      process: 22,
      started: 66,
    );
    final b = appInstanceKey(
      uri: 'ws://localhost:7071/secret/ws',
      process: 22,
      started: 66,
    );
    final c = appInstanceKey(
      uri: 'ws://localhost:7071/secret/ws',
      process: 22,
      started: 67,
    );
    expect(a, b);
    expect(a, isNot(c));
    expect(a, matches(RegExp(r'^[a-f0-9]{64}$')));
  });

  test(
    'lease is held across overlapping calls and handed off on release or close',
    () {
      final a = WriterLeases(directory: dir);
      final b = WriterLeases(directory: dir);
      addTearDown(a.close);
      addTearDown(b.close);
      expect(a.enter(key), isTrue);
      expect(a.enter(key), isTrue);
      expect(a.release(key), isFalse);
      a.leave(key);
      expect(b.acquire(key), isFalse);
      expect(b.acquire(appInstanceKey(uri: 'ws://localhost:7071/')), isTrue);
      a.leave(key);
      expect(a.release(key), isTrue);
      expect(b.acquire(key), isTrue);
      b.close();
      expect(a.acquire(key), isTrue);
      expect(
        dir.listSync().cast<File>().every((f) => f.lengthSync() == 0),
        isTrue,
      );
    },
  );

  test('idle expiry never revokes an in-flight call', () async {
    final a = WriterLeases(
      directory: dir,
      idle: const Duration(milliseconds: 10),
    );
    addTearDown(a.close);
    expect(a.enter(key), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 35));
    expect(a.owns(key), isTrue);
    a.leave(key);
    await Future<void>.delayed(const Duration(milliseconds: 35));
    expect(a.owns(key), isFalse);
  });

  test('a real competing process excludes a writer until it dies', () async {
    final script = File('${dir.path}/owner.dart')
      ..writeAsStringSync("""
import 'dart:io';
import 'package:fp_server/src/writer_lease.dart';
void main(List<String> args) async {
  final writer = WriterLeases(directory: Directory(args.first));
  stdout.writeln(writer.enter(args.last));
  await stdin.drain<void>();
}
""");
    final config = File('.dart_tool/package_config.json').absolute.path;
    final process = await Process.start(Platform.resolvedExecutable, [
      '--packages=$config',
      script.path,
      dir.path,
      key,
    ]);
    final contender = WriterLeases(directory: dir);
    addTearDown(contender.close);
    try {
      final ready = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first;
      expect(ready, 'true');
      expect(contender.acquire(key), isFalse);
    } finally {
      process.kill();
      await process.exitCode;
    }
    // On Windows `dart` runs the program in a child, which dies just after it.
    var free = false;
    for (var i = 0; i < 50 && !(free = contender.acquire(key)); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(free, isTrue);
  });
}
