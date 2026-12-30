import 'package:fp_server/fp_server.dart';
import 'package:test/test.dart';

void main() {
  const patch = r'''
diff --git a/lib/shop.dart b/lib/shop.dart
--- a/lib/shop.dart
+++ b/lib/shop.dart
@@ -19,8 +21,8 @@
-  final flag = false;
+  final flag = true;
   return Column(children: [
-    Text('Place order'),
+    Text('Buy'),
     FilledButton(
       key: const Key('send'),
-      onPressed: submit,
+      onPressed: null,
     ),
   ]);
''';
  const screen = {
    'visible': [
      {'text': 'Buy', 'source': 'lib/shop.dart:23:5'},
      {'key': 'send', 'source': 'lib/shop.dart:24:5'},
    ],
  };

  String why({
    Map args = const {},
    String? kind,
    String? location,
    Map view = screen,
    bool unmocked = false,
    String? caught,
  }) => failureDiagnosis(
    patch: patch,
    package: 'store',
    screen: view,
    args: args,
    kind: kind,
    location: location,
    unmocked: unmocked,
    caught: caught,
  );

  test('substituted copy and disabled handler use current line numbers', () {
    final text = why(args: {'text': 'Place order'}, kind: 'textNotVisible');
    expect(text, contains('"Buy"'));
    expect(text, contains('if intentional'));
    expect(text, contains('lib/shop.dart:23'));
    expect(text, isNot(contains('26')));
    final button = why(
      args: {'key': 'send', 'enabled': true},
      kind: 'enabledMismatch',
    );
    expect(button, contains('lib/shop.dart:26'));
    expect(button, isNot(contains('lib/shop.dart:23')));
  });

  test('an exact visible key is not evidence of a late text match', () {
    final text = why(
      args: {'text': 'send'},
      kind: 'textNotVisible',
      view: const {
        'visible': [
          {'key': 'send'},
        ],
      },
    );
    expect(text, isNot(contains('flaky')));
  });

  test('changing a key alone does not replace visible text', () {
    for (final prefix in ['ValueKey(', "Text('Cart', key: ValueKey("]) {
      final text = failureDiagnosis(
        patch: patch.replaceAll('Text(', prefix),
        package: 'store',
        args: {'text': 'Place order'},
        kind: 'textNotVisible',
      );
      expect(text, isNot(contains('Possible edit')));
    }
  });

  test('app frame and caught error bind exactly including package name', () {
    expect(
      why(location: 'package:store/shop.dart:21:7'),
      contains('lib/shop.dart:21'),
    );
    expect(
      why(caught: 'bad at package:store/shop.dart:21:7'),
      contains('Riverpod error frame'),
    );
    for (final frame in [
      'package:other/shop.dart:21:7',
      'lib/shop.dart:22:7',
    ]) {
      expect(why(location: frame), isNot(contains('Possible edit')));
    }
  });

  test(
    'distinguishes loading, a late target and a missed mock without guessing',
    () {
      const args = {'key': 'send'};
      expect(why(args: args, kind: 'notFound'), contains('flaky'));
      expect(why(args: args, kind: 'notActionable'), isNot(contains('flaky')));
      final loading = why(view: {'loading': true});
      expect(loading, contains('loading'));
      expect(loading, isNot(contains('Possible edit')));
      final http = why(unmocked: true, args: args, kind: 'notFound');
      expect(http, contains('Unmocked'));
      expect(http, isNot(contains('flaky')));
      expect(http, isNot(contains('lib/shop.dart:')));
    },
  );

  test(
    'nearby text does not prove a field mismatch or reveal a field value',
    () {
      const view = {
        'visible': [
          {'text': 'Total 2.05\npassword=hidden'},
        ],
      };
      final text = why(args: {'text': 'Total 205c'}, view: view);
      expect(text, contains('Total 2.05'));
      expect(text, isNot(contains('hidden')));
      expect(text.trim().split('\n').length, lessThanOrEqualTo(3));
      final field = why(
        args: {'key': 'field', 'text': 'Total 205c'},
        kind: 'valueMismatch',
        view: view,
      );
      expect(field, isNot(contains('Total')));
    },
  );
}
