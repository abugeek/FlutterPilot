// The same cases as the SDK's copy: the two must agree.
import 'package:fp_server/src/redaction.dart';
import 'package:test/test.dart';

void main() {
  group('Redaction.text', () {
    test('masks credentials in logs, URLs and JSON-ish text', () {
      expect(
        Redaction.text('signing in with api_key=LOG1 password: LOG2'),
        'signing in with api_key=<redacted> password: <redacted>',
      );
      expect(
        Redaction.text('https://x.io/login?api_key=U3&page=1&token=T4'),
        'https://x.io/login?api_key=<redacted>&page=1&token=<redacted>',
      );
      expect(
        Redaction.text('{"user": "pilot", "password": "B4", "id": 7}'),
        '{"user": "pilot", "password": "<redacted>", "id": 7}',
      );
      expect(
        Redaction.text('Authorization: Bearer abc.def-123456'),
        'Authorization: <redacted> <redacted>',
      );
      expect(
        Redaction.text('got eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOjF9.c2lnbmF0dXJl'),
        'got <redacted>',
      );
    });

    test('masks a credential inside the value of another name', () {
      expect(
        Redaction.text('Exception: /login?a=b&token=T5 failed'),
        'Exception: /login?a=b&token=<redacted> failed',
      );
      expect(
        Redaction.text('GET uri=/x?token=T6, at 12:30:45'),
        'GET uri=/x?token=<redacted>, at 12:30:45',
      );
    });

    test('masks a token on the line after its scheme', () {
      for (final gap in ['\n', '\r\n', '\t', '\u00a0']) {
        expect(
          Redaction.text('Bearer${gap}abcdef1234567890'),
          isNot(contains('abcdef')),
          reason: '${gap.codeUnits}',
        );
      }
    });

    test('names that only look alike are not secrets', () {
      for (final name in ['author', 'passengers', 'sessionCount', 'bypass']) {
        expect(Redaction.sensitiveName.hasMatch(name), isFalse, reason: name);
      }
      for (final name in ['authToken', 'userPassword', 'sessionId', 'auth']) {
        expect(Redaction.sensitiveName.hasMatch(name), isTrue, reason: name);
      }
    });

    test('short names count as whole words only', () {
      for (final name in ['pin', 'user_pin', 'userPin', 'otpCode', 'cvv']) {
        expect(Redaction.isSecret(name), isTrue, reason: name);
      }
      for (final name in ['spin', 'pinned', 'shipping', 'Pinterest', 'top']) {
        expect(Redaction.isSecret(name), isFalse, reason: name);
      }
      expect(Redaction.text('{"pin":"4821"}'), '{"pin":"<redacted>"}');
    });

    test('a secret on the log line after its name', () {
      const opens = 'flutter: password:';
      expect(
        Redaction.line('flutter:   hunter22', previous: opens),
        'flutter:   <redacted>',
      );
      const sentence = 'flutter: Signing in now';
      expect(Redaction.line(sentence, previous: opens), sentence);
      expect(Redaction.line('hunter22', previous: 'user:'), 'hunter22');
    });

    test('leaves ordinary text alone', () {
      const plain = 'Loaded 30 stories in 540 ms; page=2 of 5, user: pilot';
      expect(Redaction.text(plain), plain);
    });
  });

  group('isReadOnlySqlStatement', () {
    test('reads pass', () {
      for (final sql in [
        'SELECT * FROM users',
        "SELECT replace(name, 'a', 'b') FROM users;",
        "SELECT * FROM t WHERE note = 'please DELETE me'",
        'WITH x AS (SELECT 1) SELECT * FROM x',
        'EXPLAIN QUERY PLAN SELECT * FROM users',
        'PRAGMA table_info(users)',
        'PRAGMA main.user_version',
        "SELECT name FROM sqlite_master WHERE type='table'",
      ]) {
        expect(isReadOnlySqlStatement(sql), isTrue, reason: sql);
      }
    });

    test('writes are refused, however they are dressed', () {
      for (final sql in [
        'WITH x AS (SELECT 1) DELETE FROM users',
        'WITH x AS (SELECT 1) INSERT INTO users VALUES (1)',
        'PRAGMA main.journal_mode = DELETE',
        'PRAGMA user_version = 5',
        'PRAGMA optimize',
        'SELECT 1; DROP TABLE users',
        'SELECT * INTO backup FROM users',
        'DELETE FROM users',
        'REPLACE INTO users VALUES (1)',
        '/* SELECT */ UPDATE users SET a = 1',
        'ATTACH DATABASE "x.db" AS x',
        '',
      ]) {
        expect(isReadOnlySqlStatement(sql), isFalse, reason: sql);
      }
    });
  });
}
