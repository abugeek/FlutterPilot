import 'dart:io';

import 'package:flutterpilot_cli/src/dart_sdk.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  final exe = Platform.isWindows ? 'dart.exe' : 'dart';

  setUp(() => root = Directory.systemTemp.createTempSync('fp-dart-'));
  tearDown(() => root.deleteSync(recursive: true));

  String create(List<String> parts) {
    final file = File(p.joinAll([root.path, ...parts]))
      ..createSync(recursive: true);
    return file.path;
  }

  test('the Dart running this CLI is used as it is', () {
    final running = p.join('sdk', 'bin', exe);
    expect(findDart(running: running, environment: {}), running);
  });

  test('a compiled CLI finds the Dart inside Flutter on PATH', () {
    final dart = create(['bin', 'cache', 'dart-sdk', 'bin', exe]);
    expect(
      findDart(
        running: p.join('tools', 'fp.exe'),
        environment: {'Path': p.join(root.path, 'bin')},
      ),
      dart,
    );
  });

  test('FLUTTER_ROOT comes before PATH', () {
    final dart = create(['flutter', 'bin', 'cache', 'dart-sdk', 'bin', exe]);
    create(['other', exe]);
    expect(
      findDart(
        running: 'fp',
        environment: {
          'FLUTTER_ROOT': p.join(root.path, 'flutter'),
          'PATH': p.join(root.path, 'other'),
        },
      ),
      dart,
    );
  });
}
