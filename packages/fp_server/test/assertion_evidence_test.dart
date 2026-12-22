import 'package:fp_server/src/structured_results.dart';
import 'package:test/test.dart';

void main() {
  group('assertion evidence', () {
    test('accepts only the opt-in SDK envelope and recognized observations', () {
      final detail = assertionErrorDetails(
        '{"fpAssertion":1,"message":"wrong button","failureKind":"keyboardCovered"}',
      );
      expect(detail, (message: 'wrong button', kind: 'keyboardCovered'));
      for (final text in [
        null,
        'loading',
        '{',
        '{"error":"loading"}',
        '{"fpAssertion":2,"message":"other","failureKind":"loading"}',
        '{"fpAssertion":1,"message":"test","failureKind":"app-supplied"}',
        '{"fpAssertion":1,"message":9,"failureKind":"notFound"}',
      ]) {
        expect(assertionErrorDetails(text), isNull);
      }
    });
    test(
      'successful checks and unknown evidence never acquire a failure kind',
      () {
        for (final pass in [false, true]) {
          for (final kind in ['unknown', 'notVisible', null]) {
            final one = assertWidgetVerdict(
              check: 'key',
              passed: pass,
              failureKind: kind,
            );
            final batch = actionChainVerdict(
              passed: pass,
              completedSteps: pass ? 1 : 0,
              totalSteps: 1,
              failedStep: pass ? null : 1,
              failureKind: kind,
            );
            for (final response in [one, batch]) {
              expect(
                response['failureKind'],
                !pass && kind == 'notVisible' ? kind : null,
              );
            }
          }
        }
      },
    );
  });
}
