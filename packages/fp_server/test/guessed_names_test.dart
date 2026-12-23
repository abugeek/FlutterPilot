import 'dart:io';

import 'package:fp_server/src/code_freshness.dart';
import 'package:fp_server/src/param_aliases.dart';
import 'package:test/test.dart';

void main() {
  const wait = ['key', 'anyOf', 'timeoutMs'];

  test('a name in another case is the one the schema has', () {
    expect(withGuessedNames({'timeout_ms': 9, 'Key': 'a'}, wait), {
      'timeoutMs': 9,
      'key': 'a',
    });
  });

  test('text finds the widget where the tool takes no text of its own', () {
    expect(withGuessedNames({'text': 'Saved'}, wait), {'key': 'Saved'});
    expect(withGuessedNames({'text': 'a'}, ['key', 'text']), {'text': 'a'});
  });

  test('a name that means nothing, or both names at once, stay refused', () {
    expect(withGuessedNames({'timeout': 9}, wait), {'timeout': 9});
    expect(withGuessedNames({'text': 'a', 'key': 'b'}, wait), {
      'text': 'a',
      'key': 'b',
    });
    expect(withGuessedNames({'text': 'a'}, ['report']), {'text': 'a'});
  });

  test('only files that draw widgets are looked for on the screen', () {
    final dir = Directory.systemTemp.createTempSync('fp_unseen');
    addTearDown(() => dir.deleteSync(recursive: true));
    File file(String name, String text) => File('${dir.path}/lib/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    final page = file('page.dart', 'Widget build(BuildContext c) => x;');
    final model = file('model.dart', 'class Note {}');
    expect(widgetFilesIn([page.path, model.path, 'gone.dart'], dir.path), [
      'lib/page.dart',
    ]);
    expect(notOnScreenNote(const []), isEmpty);
    expect(notOnScreenNote(['lib/page.dart']), contains('lib/page.dart'));
  });
}
