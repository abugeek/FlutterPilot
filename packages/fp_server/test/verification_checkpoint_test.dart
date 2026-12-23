import 'dart:convert';
import 'dart:io';

import 'package:fp_server/src/verification.dart';
import 'package:fp_server/src/verification_checkpoint.dart';
import 'package:fp_server/src/writer_lease.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late Verification v;
  final key = appInstanceKey(uri: 'ws://localhost:5123/secret-token=/ws');
  VerificationCheckpoint open() => VerificationCheckpoint(root, key);

  setUp(() {
    root = Directory.systemTemp.createTempSync('fp-checkpoint-test-');
    addTearDown(() => root.deleteSync(recursive: true));
    v = Verification('Secret feature', ['Secret action', 'Secret result']);
    v.current = v.criteria.first;
    v.record('assert_widget', {'text': 'Secret'}, 'Secret', isError: false);
    v.current = v.criteria.last;
    v.record('assert_widget', {'text': 'Secret'}, 'Secret', isError: false);
  });

  test(
    'crash before receipt persists only redacted positions and blocks replay',
    () {
      final original = open();
      final id = original.begin(v);
      final raw = original.file.readAsStringSync();
      expect(raw.toLowerCase(), isNot(contains('secret')));
      expect(raw, isNot(contains('localhost')));
      expect(original.file.parent.listSync(), hasLength(1));
      final next = open();
      final restored = next.restore();
      expect(restored.criteria.first.verdict, Verdict.pass);
      expect(restored.current?.index, 2);
      expect(restored.current?.verdict, Verdict.unverified);
      expect(next.unresolved, id);
      expect(() => next.begin(restored), throwsStateError);
      expect(
        () => next.complete(restored, 'wrong', 'applied'),
        throwsStateError,
      );
      expect(() => next.complete(restored, id, 'pending'), throwsStateError);
      expect(next.finish, throwsStateError);
      next.complete(restored, id, 'not_applied');
      expect(next.unresolved, isNull);
      expect(() => original.save(v), throwsStateError);
      final fresh = open();
      fresh.restore();
      expect(fresh.unresolved, isNull);
      fresh.finish();
      expect(fresh.exists, isFalse);
      expect(() => original.save(v), throwsStateError);
    },
  );

  test(
    'failed checks survive restart and can only be reset by reselecting',
    () {
      v.record('assert_widget', {'text': 'Bad'}, 'Failed', isError: true);
      final cp = open()..save(v);
      final restored = open().restore();
      restored.record('assert_widget', {'key': 'Hi'}, 'Passed', isError: false);
      expect(restored.current!.verdict, Verdict.fail);
      restored.current!.reset();
      expect(restored.current!.verdict, Verdict.unverified);
      cp.finish();
    },
  );

  test('bounded receipts remain associated with this app alone', () {
    final cp = open()..save(v);
    final log = jsonDecode(cp.file.readAsStringSync()) as Map<String, dynamic>;
    log['writes'] = [
      for (var i = 0; i < 128; i++)
        {'id': '$i'.padLeft(16, '0'), 'outcome': 'confirmed'},
    ];
    cp.file.writeAsStringSync(jsonEncode(log));
    final next = open();
    final saved = next.restore();
    final unknown = next.begin(saved);
    next.complete(saved, unknown, 'unknown');
    final json = jsonDecode(cp.file.readAsStringSync());
    expect(json['writes'], hasLength(128));
    expect(json['writes'][0]['id'], '0000000000000001');
    expect((open()..restore()).unresolved, unknown);
    final other = VerificationCheckpoint(
      root,
      appInstanceKey(uri: 'ws://localhost:5124/'),
    );
    expect(other.exists, isFalse);
    cp.file.copySync(other.file.path);
    expect(other.restore, throwsFormatException);
    expect(() => other.save(v), throwsStateError);
  });
}
