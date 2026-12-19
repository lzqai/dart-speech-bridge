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
const _request = TranslationRequest(
  recordId: 'record-1',
  sourceVersion: 'v2',
  targetLanguage: 'en',
  segments: [TranslationSegment(id: 'line-1', text: 'Bonjour')],
);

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

Matcher _fails(String code, {bool retryable = false, bool unknown = false}) =>
    throwsA(
      isA<ProviderFailure>()
          .having((e) => e.code, 'code', code)
          .having((e) => e.retryable, 'retryable', retryable)
          .having((e) => e.submissionUnknown, 'submissionUnknown', unknown)
          .having(
            (e) => e.toString(),
            'public error message',
            isNot(contains(_privateText)),
          ),
    );

AssemblyAiTranscriptionProvider _assembly(http.Client client) {
  final provider = AssemblyAiTranscriptionProvider(
    apiKey: () async => 'fixture',
    client: client,
  );
  addTearDown(provider.close);
  return provider;
}

void main() {
  group('Deepgram', () {
    test('a timeout after sending does not trigger a second upload', () async {
      var calls = 0;
      final provider = DeepgramTranscriptionProvider(
        apiKey: () async => 'fixture',
        client: _mock((_) async {
          calls++;
          throw TimeoutException(_privateText);
        }),
      );
      addTearDown(provider.close);
      await expectLater(
        provider.start(_audio(), _options),
        _fails('timeout', unknown: true),
      );
      expect(calls, 1);
    });

    test('an invalid time range is an ambiguous submission', () async {
      final provider = DeepgramTranscriptionProvider(
        apiKey: () async => 'fixture',
        client: _mock(
          (_) async => _json({
            'metadata': {'request_id': 'request-1'},
            'results': {
              'utterances': [
                {'transcript': _privateText, 'start': 2, 'end': 1},
              ],
            },
          }),
        ),
      );
      addTearDown(provider.close);
      await expectLater(
        provider.start(_audio(), _options),
        _fails('invalid_response', unknown: true),
      );
    });
  });

  group('AssemblyAI', () {
    test('a failed upload never proceeds to job creation', () async {
      final paths = <String>[];
      final provider = _assembly(
        _mock((request) async {
          paths.add(request.url.path);
          return http.Response(_privateText, 503);
        }),
      );
      await expectLater(
        provider.start(_audio(), _options),
        _fails('service', retryable: true),
      );
      expect(paths, ['/v2/upload']);
    });

    test('a transport error during creation hides private details', () async {
      final paths = <String>[];
      final provider = _assembly(
        _mock((request) async {
          paths.add(request.url.path);
          if (request.url.path == '/v2/upload') {
            return _json({'upload_url': 'https://example.test/audio'});
          }
          throw StateError(_privateText);
        }),
      );
      await expectLater(
        provider.start(_audio(), _options),
        _fails('network', unknown: true),
      );
      expect(paths, ['/v2/upload', '/v2/transcript']);
    });

    test('a foreign handle is rejected before sending a request', () async {
      var calls = 0;
      final provider = _assembly(
        _mock((_) async {
          calls++;
          return http.Response('', 500);
        }),
      );
      await expectLater(
        provider.read(const JobHandle(id: 'job-1', provider: 'deepgram')),
        _fails('invalid_response'),
      );
      expect(calls, 0);
    });

    test('a response for a different job cannot replace the result', () async {
      final provider = _assembly(
        _mock(
          (_) async =>
              _json({'id': 'job-2', 'status': 'completed', 'text': ''}),
        ),
      );
      await expectLater(provider.read(_job), _fails('invalid_response'));
    });

    test('a completed job preserves milliseconds and speaker labels', () async {
      final provider = _assembly(
        _mock(
          (_) async => _json({
            'id': _job.id,
            'status': 'completed',
            'utterances': [
              {'text': 'Hello', 'start': 125, 'end': 1500, 'speaker': 'A'},
            ],
          }),
        ),
      );
      final update = await provider.read(_job);
      expect(update.status, ProviderJobStatus.succeeded);
      final segment = update.result!.segments.single;
      expect(segment.start, const Duration(milliseconds: 125));
      expect(segment.end, const Duration(milliseconds: 1500));
      expect(segment.speakerId, 'A');
      expect(segment.text, 'Hello');
    });

    test('a failed job publishes only a stable error code', () async {
      final provider = _assembly(
        _mock(
          (_) async =>
              _json({'id': _job.id, 'status': 'error', 'error': _privateText}),
        ),
      );
      final update = await provider.read(_job);
      expect(update.status, ProviderJobStatus.failed);
      expect(update.result, isNull);
      expect(update.errorCode, 'service');
    });
  });

  group('Translation', () {
    for (final adapter in ['Azure', 'Gemini']) {
      test(
        '$adapter handles credential errors before uploading text',
        () async {
          var calls = 0;
          final client = _mock((_) async {
            calls++;
            return http.Response('', 500);
          });
          for (final (key, code) in [
            ('', 'missing_key'),
            ('a\nb', 'auth'),
            (null, 'unavailable'),
          ]) {
            Future<String> readKey() async =>
                key ?? (throw StateError(_privateText));
            final provider = adapter == 'Azure'
                ? AzureTranslationProvider(
                    apiKey: readKey,
                    region: () async => 'global',
                    client: client,
                  )
                : GeminiTranslationProvider(
                    apiKey: readKey,
                    model: () async => 'fixture-model',
                    client: client,
                  );
            addTearDown(provider.close);
            await expectLater(provider.translate(_request), _fails(code));
          }
          expect(calls, 0);
        },
      );
    }

    test(
      'Azure rejects an untrusted endpoint before reading the key',
      () async {
        var reads = 0;
        var calls = 0;
        final provider = AzureTranslationProvider(
          apiKey: () async {
            reads++;
            return 'fixture';
          },
          region: () async => 'global',
          endpoint: () async => 'https://example.test/$_privateText',
          client: _mock((_) async {
            calls++;
            return http.Response('', 500);
          }),
        );
        addTearDown(provider.close);
        await expectLater(
          provider.translate(_request),
          _fails('invalid_endpoint'),
        );
        expect(reads, 0);
        expect(calls, 0);
      },
    );

    test('Azure rejects a translation in the wrong language', () async {
      final provider = AzureTranslationProvider(
        apiKey: () async => 'fixture',
        region: () async => 'global',
        client: _mock(
          (_) async => _json([
            {
              'translations': [
                {'text': _privateText, 'to': 'de'},
              ],
            },
          ]),
        ),
      );
      addTearDown(provider.close);
      await expectLater(
        provider.translate(_request),
        _fails('invalid_response'),
      );
    });

    for (final defect in ['stale batch', 'unexpected segment']) {
      test('Gemini rejects a response with $defect', () async {
        final provider = _gemini((version, entries) {
          if (defect == 'unexpected segment') entries.single['id'] = 'other';
          return _reply(defect == 'stale batch' ? 'stale' : version, entries);
        });
        await expectLater(
          provider.translate(_request),
          _fails('invalid_response'),
        );
      });
    }

    test(
      'Gemini keeps local identifiers private and rejoins long text',
      () async {
        final tags = <String>{};
        const local = 'private-identifier';
        final longText = '🌍语' * 1900;
        final provider = _gemini((tag, entries) {
          expect(tags.add(tag), isTrue);
          expect(tag, isNot(contains(local)));
          expect(jsonEncode(entries), isNot(contains(local)));
          return _reply(tag, entries);
        });
        final result = await provider.translate(
          TranslationRequest(
            recordId: '$local-record',
            sourceVersion: '$local-version',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(id: '$local-line', text: longText),
              const TranslationSegment(id: '$local-blank', text: ' '),
              const TranslationSegment(id: '$local-tail', text: 'End'),
            ],
          ),
        );
        expect(tags.length, greaterThan(1));
        expect(result.segments.map((s) => s.id), [
          '$local-line',
          '$local-blank',
          '$local-tail',
        ]);
        expect(result.segments.map((s) => s.text), [longText, ' ', 'End']);
      },
    );
  });
}

GeminiTranslationProvider _gemini(
  http.Response Function(String, List<Map<String, dynamic>>) reply,
) {
  final provider = GeminiTranslationProvider(
    apiKey: () async => 'fixture',
    model: () async => 'fixture-model',
    client: _mock((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final contents =
          (body['contents'] as List<dynamic>).single as Map<String, dynamic>;
      final part =
          (contents['parts'] as List<dynamic>).single as Map<String, dynamic>;
      final data = jsonDecode(part['text'] as String) as Map<String, dynamic>;
      return reply(
        data['sourceVersion'] as String,
        (data['segments'] as List<dynamic>).cast<Map<String, dynamic>>(),
      );
    }),
  );
  addTearDown(provider.close);
  return provider;
}

http.Response _reply(String version, List<Map<String, dynamic>> entries) {
  final content = jsonEncode({
    'sourceVersion': version,
    'segments': [
      for (final e in entries) {'id': e['id'], 'text': e['text']},
    ],
  });
  return _json({
    'candidates': [
      {
        'finishReason': 'STOP',
        'content': {
          'parts': [
            {'text': content},
          ],
        },
      },
    ],
  });
}
