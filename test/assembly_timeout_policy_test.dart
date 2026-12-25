import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

const _privateText = 'synthetic-private-detail';
const _options = TranscriptionOptions();
const _job = JobHandle(id: 'job-1', provider: 'assemblyai');
const _uploadUrl = 'https://example.test/audio';

AudioInput _audio() => AudioInput(
  recordId: 'record-1',
  fileName: 'fixture.wav',
  mimeType: 'audio/wav',
  bytes: Uint8List.fromList([82, 73, 70, 70]),
);

http.Client _mock(Future<http.Response> Function(http.Request) handler) {
  final client = MockClient(handler);
  addTearDown(client.close);
  return client;
}

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

AssemblyAiTranscriptionProvider _assembly(http.Client client) {
  final provider = AssemblyAiTranscriptionProvider(
    apiKey: () async => 'fixture',
    client: client,
  );
  addTearDown(provider.close);
  return provider;
}

Matcher _fails(
  String code, {
  required bool retryable,
  required bool submissionUnknown,
}) => throwsA(
  isA<ProviderFailure>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.retryable, 'retryable', retryable)
      .having(
        (e) => e.submissionUnknown,
        'submissionUnknown',
        submissionUnknown,
      )
      .having(
        (e) => e.toString(),
        'public error message',
        isNot(contains(_privateText)),
      ),
);

void main() {
  group('AssemblyAI HTTP 408 timeout policy', () {
    test('upload HTTP 408 is retryable like a local TimeoutException without '
        'submitting', () async {
      final http408Requests = <String>[];
      final http408Provider = _assembly(
        _mock((request) async {
          http408Requests.add('${request.method} ${request.url.path}');
          return http.Response(_privateText, 408);
        }),
      );
      await expectLater(
        http408Provider.start(_audio(), _options),
        _fails('service', retryable: true, submissionUnknown: false),
      );
      expect(http408Requests, ['POST /v2/upload']);

      final timeoutRequests = <String>[];
      final timeoutProvider = _assembly(
        _mock((request) async {
          timeoutRequests.add('${request.method} ${request.url.path}');
          throw TimeoutException(_privateText);
        }),
      );
      await expectLater(
        timeoutProvider.start(_audio(), _options),
        _fails('timeout', retryable: true, submissionUnknown: false),
      );
      expect(timeoutRequests, ['POST /v2/upload']);
    });

    test(
      'submit POST HTTP 408 stays non-retryable and submissionUnknown without '
      'duplicate submission',
      () async {
        final http408Requests = <String>[];
        final http408Provider = _assembly(
          _mock((request) async {
            http408Requests.add('${request.method} ${request.url.path}');
            if (request.url.path == '/v2/upload') {
              return _json({'upload_url': _uploadUrl});
            }
            return http.Response(_privateText, 408);
          }),
        );
        await expectLater(
          http408Provider.start(_audio(), _options),
          _fails('service', retryable: false, submissionUnknown: true),
        );
        expect(http408Requests, ['POST /v2/upload', 'POST /v2/transcript']);

        final timeoutRequests = <String>[];
        final timeoutProvider = _assembly(
          _mock((request) async {
            timeoutRequests.add('${request.method} ${request.url.path}');
            if (request.url.path == '/v2/upload') {
              return _json({'upload_url': _uploadUrl});
            }
            throw TimeoutException(_privateText);
          }),
        );
        await expectLater(
          timeoutProvider.start(_audio(), _options),
          _fails('timeout', retryable: false, submissionUnknown: true),
        );
        expect(timeoutRequests, ['POST /v2/upload', 'POST /v2/transcript']);
      },
    );

    test(
      'status GET HTTP 408 is retryable like a local TimeoutException without '
      'auto-retry',
      () async {
        final http408Requests = <String>[];
        final http408Provider = _assembly(
          _mock((request) async {
            http408Requests.add('${request.method} ${request.url.path}');
            return http.Response(_privateText, 408);
          }),
        );
        await expectLater(
          http408Provider.read(_job),
          _fails('service', retryable: true, submissionUnknown: false),
        );
        expect(http408Requests, ['GET /v2/transcript/${_job.id}']);

        final timeoutRequests = <String>[];
        final timeoutProvider = _assembly(
          _mock((request) async {
            timeoutRequests.add('${request.method} ${request.url.path}');
            throw TimeoutException(_privateText);
          }),
        );
        await expectLater(
          timeoutProvider.read(_job),
          _fails('timeout', retryable: true, submissionUnknown: false),
        );
        expect(timeoutRequests, ['GET /v2/transcript/${_job.id}']);
      },
    );

    test(
      'caller-driven retries after 408 across all stages submit only once',
      () async {
        final requests = <String>[];
        var uploadCalls = 0;
        var readCalls = 0;
        final provider = _assembly(
          _mock((request) async {
            requests.add('${request.method} ${request.url.path}');
            if (request.url.path == '/v2/upload') {
              uploadCalls++;
              if (uploadCalls == 1) {
                return http.Response(_privateText, 408);
              }
              return _json({'upload_url': _uploadUrl});
            }
            if (request.url.path == '/v2/transcript') {
              return _json({'id': _job.id});
            }
            readCalls++;
            if (readCalls == 1) {
              return http.Response(_privateText, 408);
            }
            return _json({
              'id': _job.id,
              'status': 'completed',
              'utterances': [
                {'text': 'Hello', 'start': 100, 'end': 500},
              ],
            });
          }),
        );

        await expectLater(
          provider.start(_audio(), _options),
          _fails('service', retryable: true, submissionUnknown: false),
        );
        expect(requests, ['POST /v2/upload']);

        final handle = await provider.start(_audio(), _options);
        expect(handle.id, _job.id);
        expect(handle.provider, 'assemblyai');
        expect(requests, [
          'POST /v2/upload',
          'POST /v2/upload',
          'POST /v2/transcript',
        ]);

        await expectLater(
          provider.read(handle),
          _fails('service', retryable: true, submissionUnknown: false),
        );
        expect(requests, [
          'POST /v2/upload',
          'POST /v2/upload',
          'POST /v2/transcript',
          'GET /v2/transcript/${_job.id}',
        ]);

        final update = await provider.read(handle);
        expect(update.status, ProviderJobStatus.succeeded);
        expect(update.result!.segments.single.text, 'Hello');
        expect(requests, [
          'POST /v2/upload',
          'POST /v2/upload',
          'POST /v2/transcript',
          'GET /v2/transcript/${_job.id}',
          'GET /v2/transcript/${_job.id}',
        ]);
      },
    );
  });

  group('AssemblyAI preserved HTTP error semantics', () {
    test('preserves 429, 403, 5xx, and non-408 4xx on upload', () async {
      for (final (status, code, retryable, submissionUnknown) in const [
        (429, 'rate_limited', true, false),
        (403, 'auth', false, false),
        (500, 'service', true, false),
        (503, 'service', true, false),
        (400, 'service', false, false),
      ]) {
        final requests = <String>[];
        final provider = _assembly(
          _mock((request) async {
            requests.add('${request.method} ${request.url.path}');
            return http.Response(_privateText, status);
          }),
        );
        await expectLater(
          provider.start(_audio(), _options),
          _fails(
            code,
            retryable: retryable,
            submissionUnknown: submissionUnknown,
          ),
        );
        expect(requests, ['POST /v2/upload']);
      }
    });

    test('preserves 429, 403, 5xx, and non-408 4xx on submit POST', () async {
      for (final (status, code, retryable, submissionUnknown) in const [
        (429, 'rate_limited', true, false),
        (403, 'auth', false, false),
        (500, 'service', false, true),
        (503, 'service', false, true),
        (400, 'service', false, false),
      ]) {
        final requests = <String>[];
        final provider = _assembly(
          _mock((request) async {
            requests.add('${request.method} ${request.url.path}');
            if (request.url.path == '/v2/upload') {
              return _json({'upload_url': _uploadUrl});
            }
            return http.Response(_privateText, status);
          }),
        );
        await expectLater(
          provider.start(_audio(), _options),
          _fails(
            code,
            retryable: retryable,
            submissionUnknown: submissionUnknown,
          ),
        );
        expect(requests, ['POST /v2/upload', 'POST /v2/transcript']);
      }
    });

    test('preserves 429, 403, 5xx, and non-408 4xx on status GET', () async {
      for (final (status, code, retryable, submissionUnknown) in const [
        (429, 'rate_limited', true, false),
        (403, 'auth', false, false),
        (500, 'service', true, false),
        (503, 'service', true, false),
        (400, 'service', false, false),
      ]) {
        final requests = <String>[];
        final provider = _assembly(
          _mock((request) async {
            requests.add('${request.method} ${request.url.path}');
            return http.Response(_privateText, status);
          }),
        );
        await expectLater(
          provider.read(_job),
          _fails(
            code,
            retryable: retryable,
            submissionUnknown: submissionUnknown,
          ),
        );
        expect(requests, ['GET /v2/transcript/${_job.id}']);
      }
    });
  });
}
