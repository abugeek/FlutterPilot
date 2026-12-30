import 'dart:io';

import 'package:fp_server/src/flow_impact.dart';
import 'package:fp_server/src/guard_inputs.dart';
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart';

void main() {
  late Directory root;
  late File config;
  const source = '''
const caption = 'Pay';
final price = rate();
int rate() => 3;
class Checkout extends Base {
  String label() => 'buy';
}
''';

  File write(String path, String text) => File('${root.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  FlowImpact read() => FlowImpact(GuardInputs(root, config));

  SourceReport report({bool visited = false, String file = 'checkout.dart'}) =>
      SourceReport(
        scripts: [ScriptRef(uri: 'package:shop/$file')],
        ranges: [
          SourceReportRange(
            scriptIndex: 0,
            startPos: source.indexOf('int rate'),
            endPos: source.indexOf('3;') + 1,
            compiled: true,
            coverage: SourceReportCoverage(hits: [source.indexOf('3;')]),
          ),
          SourceReportRange(
            scriptIndex: 0,
            startPos: source.indexOf('class'),
            endPos: source.lastIndexOf('}'),
            compiled: visited,
          ),
        ],
      );
  FlowCoverage coverage({bool visited = false}) =>
      FlowCoverage()..include(report(visited: visited), 'package:shop/');

  setUp(() {
    root = Directory.systemTemp.createTempSync('impact-');
    config = write('.dart_tool/package_config.json', '{"packages":[]}');
    write('lib/checkout.dart', source);
    Directory('${root.path}/.dart_tool/flutterpilot').createSync();
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('only bodies proven cold on every isolate can change', () {
    final background = coverage()
      ..include(report(visited: true), 'package:shop/');
    final partial = coverage()
      ..include(report(file: 'other.dart'), 'package:shop/');
    read()
      ..record('home', coverage())
      ..record('pay', coverage(visited: true))
      ..record('background', background)
      ..record('partial', partial)
      ..save();
    write('lib/checkout.dart', source.replaceFirst('buy', 'purchase'));
    final edited = read();
    expect(edited.unaffected('home'), isTrue);
    for (final name in ['pay', 'background', 'partial', 'missing']) {
      expect(edited.unaffected(name), isFalse, reason: name);
    }
    edited
      ..record('pay', null)
      ..save();
    expect(read().unaffected('pay'), isFalse);
    write('lib/checkout.dart', source.replaceFirst('3;', '4;'));
    expect(read().unaffected('home'), isFalse);
  });

  test('declarations, missing coverage and build inputs always invalidate', () {
    read()
      ..record('home', coverage())
      ..save();
    for (final (before, after) in [
      ('Pay', 'Buy'),
      ('price = rate()', 'price = 4'),
      ('extends Base', 'extends Other'),
      ('extends Base', 'extends Base with Tax'),
      ('String label', 'String other() => "new"; String label'),
      ('String label', 'dynamic label'),
      ('Checkout', 'Cart'),
    ]) {
      write('lib/checkout.dart', source.replaceFirst(before, after));
      expect(read().unaffected('home'), isFalse, reason: after);
    }
    write('lib/checkout.dart', source);
    expect(read().unaffected('home'), isTrue);
    for (final name in [
      'assets/logo',
      'pubspec.yaml',
      'lib/new.dart',
      'flutterpilot/scenarios/test.json',
    ]) {
      final file = write(name, 'different');
      expect(read().unaffected('home'), isFalse, reason: name);
      file.deleteSync();
    }
    write('.dart_tool/flutterpilot/impact.json', '{}');
    expect(read().unaffected('home'), isFalse);
  });

  test('a changed theme, generated file, extension or mixin runs all', () {
    for (final (name, code) in [
      ('theme.dart', source),
      ('routes.dart', source),
      ('model.g.dart', source),
      (
        'tax.dart',
        source.replaceFirst('class Checkout extends Base', 'mixin Tax'),
      ),
      (
        'money.dart',
        source.replaceFirst(
          'class Checkout extends Base',
          'extension Money on int',
        ),
      ),
    ]) {
      write('lib/$name', code);
      read()
        ..record(
          'home',
          FlowCoverage()..include(report(file: name), 'package:shop/'),
        )
        ..save();
      write('lib/$name', code.replaceFirst('buy', 'order'));
      expect(read().unaffected('home'), isFalse, reason: name);
    }
  });

  test('reference requires an intact kernel and identical non-Dart inputs', () {
    final snapshot = root.createTempSync('.dart_tool/flutterpilot/test-');
    final kernel = write('.dart_tool/test.dill', 'old');
    read().rememberBuild(kernel);
    expect(read().reference(snapshot), isNull);
    write('lib/checkout.dart', 'new');
    expect(read().reference(snapshot)?.readAsStringSync(), 'old');
    final asset = write('assets/image', 'new');
    expect(read().reference(snapshot), isNull);
    asset.deleteSync();
    write('.dart_tool/flutterpilot/impact.base.dill', 'corrupt');
    expect(read().reference(snapshot), isNull);
  });

  test('interrupted forced replay cannot resurrect an earlier pass', () {
    read()
      ..record('retry', coverage())
      ..record('other', coverage())
      ..save();
    read().begin(['retry']);
    // Simulate losing the worker before recording results or saving again.
    expect(read().unaffected('retry'), isFalse);
    expect(read().unaffected('other'), isTrue);
  });

  test('a single asset includes variants even in skipped directories', () {
    write('pubspec.yaml', 'flutter:\n  assets: [test/logo.png]');
    write('test/logo.png', 'base');
    final variant = write('test/2.0x/logo.png', 'old');
    read()
      ..record('home', coverage())
      ..save();
    variant.writeAsStringSync('new');
    expect(read().unaffected('home'), isFalse);
  });

  test('even unused Dart code can be a bundled asset', () {
    write(
      'pubspec.yaml',
      'flutter:\n  assets: [test/logo.png, lib/checkout.dart]',
    );
    final logo = write('test/logo.png', 'a');
    read()
      ..record('home', coverage())
      ..save();
    expect(read().unaffected('home'), isTrue);
    logo.writeAsStringSync('b');
    expect(read().unaffected('home'), isFalse);
    logo.writeAsStringSync('a');
    write('lib/checkout.dart', source.replaceFirst('buy', 'order'));
    expect(read().unaffected('home'), isFalse);
  });
}
