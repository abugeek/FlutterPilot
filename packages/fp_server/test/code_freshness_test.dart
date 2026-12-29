import 'dart:io';

import 'package:fp_server/src/code_freshness.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart';

class _Vm extends Mock implements VmService {}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fp_fresh_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String path, DateTime at) => File('${tmp.path}/$path')
    ..createSync(recursive: true)
    ..setLastModifiedSync(at);

  final started = DateTime(2026, 10, 11, 9);

  test(
    'only a live snapshot on the same connection can skip VM metadata',
    () async {
      write('pubspec.yaml', started);
      final metadata = FreshnessSource();
      final vm = _Vm();
      var id = 'main';
      var calls = 0;
      when(vm.getVM).thenAnswer((_) async {
        calls++;
        return VM(
          startTime: 1,
          isolates: [
            IsolateRef(id: 'worker'),
            IsolateRef(id: id),
          ],
        );
      });
      when(() => vm.getIsolate(any())).thenAnswer(
        (_) async => Isolate(
          startTime: 2,
          rootLib: LibraryRef(
            uri: Uri.file('${tmp.path}/lib/main.dart').toString(),
          ),
        ),
      );
      Future<AppSource?> snapshot(int generation) =>
          metadata.resolve(vm, generation: generation, respondingIsolate: id);
      final first = await snapshot(1);
      expect(first!.isolateId, id);
      expect(first.root, tmp.path.replaceAll(r'\', '/'));
      expect(await snapshot(1), first);
      expect(calls, 1);
      await metadata.resolve(vm, generation: 1);
      expect(calls, 2);
      await snapshot(2);
      expect(calls, 3);
      id = 'restarted';
      expect((await snapshot(2))!.isolateId, 'restarted');
      expect(calls, 4);
      metadata.reset();
      await snapshot(2);
      expect(calls, 5);
    },
  );

  test(
    'cold reload reuses discovery, then requires a live matching ping',
    () async {
      write('pubspec.yaml', started);
      final metadata = FreshnessSource();
      final vm = _Vm();
      final info = VM(startTime: 1, isolates: [IsolateRef(id: 'main')]);
      final isolate = Isolate(
        id: 'main',
        startTime: 2,
        rootLib: LibraryRef(
          uri: Uri.file('${tmp.path}/lib/main.dart').toString(),
        ),
      );
      final source = await metadata.resolve(
        vm,
        generation: 1,
        respondingIsolate: 'main',
        discovered: (info, isolate),
      );
      expect(source!.isolateStarted.millisecondsSinceEpoch, 2);
      expect(
        await metadata.resolve(vm, generation: 1, respondingIsolate: 'main'),
        source,
      );
      verifyNever(vm.getVM);
      verifyNever(() => vm.getIsolate(any()));
    },
  );

  test(
    'rediscovery, reconnect and a reset during a VM read invalidate metadata',
    () async {
      write('pubspec.yaml', started);
      final cache = FreshnessSource();
      final first = _Vm(), second = _Vm();
      final info = VM(startTime: 1, isolates: [IsolateRef(id: 'ui')]);
      Isolate isolate(int time) => Isolate(
        id: 'ui',
        startTime: time,
        rootLib: LibraryRef(
          uri: File('${tmp.path}/lib/main.dart').uri.toString(),
        ),
      );
      Future<AppSource?> read(_Vm vm, [int? time]) => cache.resolve(
        vm,
        generation: 1,
        respondingIsolate: 'ui',
        discovered: time == null ? null : (info, isolate(time)),
      );
      await read(first, 1);
      expect((await read(first, 2))!.isolateStarted.millisecondsSinceEpoch, 2);
      when(second.getVM).thenAnswer((_) async => info);
      when(() => second.getIsolate('ui')).thenAnswer((_) async => isolate(3));
      expect((await read(second))!.isolateStarted.millisecondsSinceEpoch, 3);
      cache.reset();
      final pending = read(second);
      cache.reset();
      expect(await pending, isNull);
      expect((await read(second))!.isolateStarted.millisecondsSinceEpoch, 3);
      verify(second.getVM).called(3);
      expect(
        await cache.resolve(
          second,
          generation: 1,
          respondingIsolate: 'ui',
          discovered: (info, Isolate(id: 'ui')),
        ),
        isNull,
      );
      when(() => second.getIsolate('ui')).thenAnswer((_) async => isolate(4));
      expect((await read(second))!.isolateStarted.millisecondsSinceEpoch, 4);
    },
  );

  test('an app that runs what is on disk has nothing to say', () {
    write('lib/main.dart', started.subtract(const Duration(minutes: 5)));
    write('pubspec.lock', started.subtract(const Duration(minutes: 5)));
    final fresh = codeFreshness(
      tmp.path,
      codeLoaded: started,
      appStarted: started,
    );
    expect(fresh.fresh, isTrue);
    expect(fresh.note(hotReload: true), isNull);
  });

  test('Dart files edited after the last reload are named', () {
    write('lib/main.dart', started.subtract(const Duration(minutes: 5)));
    write('lib/a.dart', started.add(const Duration(minutes: 1)));
    write('lib/src/b.dart', started.add(const Duration(minutes: 2)));
    final stale = codeFreshness(
      tmp.path,
      codeLoaded: started,
      appStarted: started,
    );
    expect(stale.dart, ['lib/src/b.dart', 'lib/a.dart']);
    final note = stale.note(hotReload: true)!;
    expect(note, contains('2 Dart files (lib/src/b.dart, lib/a.dart)'));
    expect(note, contains('hot_reload'));
    expect(
      stale.note(hotReload: false),
      contains('profile build cannot hot reload'),
    );
  });

  test('a reload since the edit makes it fresh again', () {
    write('lib/a.dart', started.add(const Duration(minutes: 1)));
    final fresh = codeFreshness(
      tmp.path,
      codeLoaded: started.add(const Duration(minutes: 3)),
      appStarted: started,
    );
    expect(fresh.fresh, isTrue);
  });

  test('a changed pubspec.lock needs a new build, whatever was reloaded', () {
    write('pubspec.lock', started.add(const Duration(minutes: 1)));
    write('lib/a.dart', started.add(const Duration(minutes: 1)));
    final stale = codeFreshness(
      tmp.path,
      codeLoaded: started.add(const Duration(minutes: 3)),
      appStarted: started,
    );
    expect(stale.relaunch, ['pubspec.lock']);
    final note = stale.note(hotReload: true)!;
    expect(note, contains('pubspec.lock changed since the app was built'));
    expect(note, contains('launch_app(relaunch: true)'));
  });

  test(
    'a workspace member checks the shared lock, a nested standalone app does not',
    () {
      write('.dart_tool/package_config.json', started);
      write('pubspec.lock', started.add(const Duration(minutes: 1)));
      write('apps/shop/lib/main.dart', started);
      List<String> changes() => codeFreshness(
        '${tmp.path}/apps/shop',
        codeLoaded: started,
        appStarted: started,
      ).relaunch;
      expect(changes(), isEmpty);
      write('apps/shop/.dart_tool/pub/workspace_ref.json', started);
      expect(changes(), ['../../pubspec.lock']);
    },
  );

  test('many files are counted, three are named', () {
    for (var i = 0; i < 6; i++) {
      write('lib/f$i.dart', started.add(Duration(minutes: i + 1)));
    }
    final note = codeFreshness(
      tmp.path,
      codeLoaded: started,
      appStarted: started,
    ).note(hotReload: true)!;
    expect(
      note,
      contains('6 Dart files (lib/f5.dart, lib/f4.dart, lib/f3.dart, +3)'),
    );
  });
}
