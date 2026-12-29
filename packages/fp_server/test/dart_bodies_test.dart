import 'package:fp_server/src/dart_bodies.dart';
import 'package:test/test.dart';

void main() {
  test('omit only typed bodies, preserving delimiters and trivia', () {
    const block = r"""
{
  /* } /* " */ ] */ // }
  int local() => 42;
  return r'${}' '''line
  ${{'key': () { return "${local()}"; }}['key']()}''' "end\"";
}""";
    const expression = r'''r""" ); } """ /* ; */ '🙂' "${f("}")}"''';
    const source =
        '''
void main() {}
untyped() => 0;
String top() $block
final callback = () { return 1; };
class C {
  C() : value = 1, fail = (() => throw StateError("fail")) {}
  final void Function() fail;
  factory C.make() => C();
  final int value;
  static inferred() => 0;
  get inferredGetter => value;
  @override
  Future<String?> label({int n = 1}) async => /* start */ $expression /* end */;
  int get length => value + 1;
  (int, int) pair() => (1, 2);
}
mixin class M { int ignored() => 1; }
class D extends C with M { int ignored() => 2; }
extension E on C { int ignored() => 3; }
extension on (String, int) { int ignored() => 4; }
''';
    expect(
      [for (final (a, b) in dartBodies(source)!) source.substring(a, b)],
      [block, expression, 'value + 1'],
    );

    expect(dartBodies(source.replaceFirst(r'${{', r'${')), isNull);
    for (final broken in [
      r'int f() => \;',
      "/// @docImport 'foo.dart;",
      '/// {@macro widget',
      '/// @endtemplate}',
      '/*',
      'void f() { [) }',
      'String f() => "oops;',
      r'''String f() => "${foo({})";''',
      'int f() => 1',
      'int get a => 42 int get b => 0;',
      "const url = https://example.com';",
      r"String f() => '$const Object()}';",
      'void f(final int n) {}',
    ]) {
      expect(dartBodies(source + broken), isNull, reason: broken);
    }
  });
}
