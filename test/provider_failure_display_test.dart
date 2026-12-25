import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

void main() {
  group('ProviderFailure.toString', () {
    test('keeps valid short error codes and output format', () {
      final validCodes = <String>[
        'rate_limited',
        'http_502',
        'service-unavailable',
        'provider.timeout',
        'HTTP_429',
        'a',
        'a' * 64,
      ];

      for (final code in validCodes) {
        final failure = ProviderFailure(code);
        expect(failure.toString(), 'ProviderFailure($code)');
        expect(failure.code, code);
      }
    });

    test('replaces overly long, multiline, URL, space, and body codes with a '
        'stable short placeholder', () {
      final unsafeCodes = <String>[
        '',
        '   ',
        'a' * 65,
        'err_' * 40,
        'rate_limited\nsynthetic_body',
        'rate_limited\r\nHTTP/1.1 500',
        'rate_limited\tcontextual',
        'https://api.example.test/v1/listen?key=synthetic_key',
        'http://127.0.0.1:8080/jobs/42',
        'api.example.test/v1/audio?token=synthetic_token',
        'rate limited',
        ' rate_limited ',
        '{"error":"synthetic upstream body","token":"synthetic_token"}',
        '<html><body>502 Bad Gateway</body></html>',
        'ClientException: synthetic upstream detail',
        '.leading_dot',
        'trailing_dot.',
        'double..dot',
        '上游合成错误正文',
      ];

      for (final code in unsafeCodes) {
        final rendered = ProviderFailure(code).toString();
        expect(
          rendered,
          'ProviderFailure(redacted_code)',
          reason: 'code=$code',
        );
        expect(rendered, isNot(contains('\n')));
        expect(rendered, isNot(contains('\r')));
        expect(rendered, isNot(contains(' ')));
        expect(rendered, isNot(contains('example.test')));
        expect(rendered, isNot(contains('synthetic')));
      }
    });

    test('preserves const constructor, public fields, and Exception type', () {
      const unsafeFailure = ProviderFailure(
        'https://api.example.test/v1/transcribe?key=synthetic_secret',
        retryable: true,
        submissionUnknown: true,
      );

      expect(unsafeFailure, isA<Exception>());
      expect(
        unsafeFailure.code,
        'https://api.example.test/v1/transcribe?key=synthetic_secret',
      );
      expect(unsafeFailure.retryable, isTrue);
      expect(unsafeFailure.submissionUnknown, isTrue);
      expect(unsafeFailure.toString(), 'ProviderFailure(redacted_code)');

      const defaultFailure = ProviderFailure('auth_failed');
      expect(defaultFailure.code, 'auth_failed');
      expect(defaultFailure.retryable, isFalse);
      expect(defaultFailure.submissionUnknown, isFalse);
      expect(defaultFailure.toString(), 'ProviderFailure(auth_failed)');
    });
  });
}
