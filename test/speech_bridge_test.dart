import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

AudioInput _input() => AudioInput(
  recordId: 'local-a',
  fileName: 'sample.wav',
  mimeType: 'audio/wav',
  bytes: Uint8List.fromList([82, 73, 70, 70]),
);

const _translation = TranslationRequest(
  recordId: 'local-a',
  sourceVersion: 'v1',
  targetLanguage: 'en',
  segments: [
    TranslationSegment(id: 'segment-a', text: '你好'),
    TranslationSegment(id: 'segment-b', text: ' '),
  ],
);

http.Response _json(Object data) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  test('inline speech results can be read without a second call', () async {
    var sent = 0;
    final client = MockClient((request) async {
      sent++;
      return _json({
        'metadata': {'request_id': 'speech-a'},
        'results': {
          'utterances': [
            {'transcript': '你好', 'start': 0.125, 'end': 1.5},
          ],
        },
      });
    });
    addTearDown(client.close);
    final TranscriptionProvider speech = DeepgramTranscriptionProvider(
      apiKey: () async => 'fixture',
      client: client,
    );
    addTearDown(speech.close);
    final job = await speech.start(_input(), const TranscriptionOptions());
    final update = await speech.read(job);
    expect(update.status, ProviderJobStatus.succeeded);
    expect(update.result!.segments.single.text, '你好');
    expect(
      update.result!.segments.single.start,
      const Duration(milliseconds: 125),
    );
    expect(sent, 1);
  });

  test('queued speech jobs can be resumed from the provider and ID', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return switch (request.url.path) {
        '/v2/upload' => _json({'upload_url': 'https://example.test/file'}),
        '/v2/transcript' => _json({'id': 'job-a'}),
        '/v2/transcript/job-a' => _json({'id': 'job-a', 'status': 'queued'}),
        _ => throw StateError('Unexpected request'),
      };
    });
    addTearDown(client.close);
    final TranscriptionProvider speech = AssemblyAiTranscriptionProvider(
      apiKey: () async => 'fixture',
      client: client,
    );
    addTearDown(speech.close);
    final job = await speech.start(_input(), const TranscriptionOptions());
    expect(job.result, isNull);
    final restored = JobHandle(id: job.id, provider: job.provider);
    expect((await speech.read(restored)).status, ProviderJobStatus.running);
    expect(paths, ['/v2/upload', '/v2/transcript', '/v2/transcript/job-a']);
  });

  test('translation adapters preserve IDs, order and blank segments', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/translate') {
        return _json([
          {
            'translations': [
              {'text': 'Hello', 'to': 'en'},
            ],
          },
        ]);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final items = body['contents'] as List<dynamic>;
      final parts =
          (items.single as Map<String, dynamic>)['parts'] as List<dynamic>;
      final payload = jsonDecode(
        (parts.single as Map<String, dynamic>)['text'] as String,
      ) as Map<String, dynamic>;
      return _json({
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'parts': [
                {
                  'text': jsonEncode({
                    'sourceVersion': payload['sourceVersion'],
                    'segments': [
                      {'id': 's0', 'text': 'Hello'},
                    ],
                  }),
                },
              ],
            },
          },
        ],
      });
    });
    addTearDown(client.close);
    for (final provider in <TranslationProvider>[
      AzureTranslationProvider(
        apiKey: () async => 'fixture',
        region: () async => 'global',
        client: client,
      ),
      GeminiTranslationProvider(
        apiKey: () async => 'fixture',
        model: () async => 'example-model',
        client: client,
      ),
    ]) {
      addTearDown(provider.close);
      final result = await provider.translate(_translation);
      expect(result.segments.map((s) => s.id), ['segment-a', 'segment-b']);
      expect(result.segments.map((s) => s.text), ['Hello', ' ']);
    }
  });

  test('missing and malformed credentials never trigger uploads', () async {
    var sent = 0;
    final client = MockClient((request) async {
      sent++;
      return http.Response('', 403);
    });
    addTearDown(client.close);
    for (final (key, code) in [('', 'missing_key'), ('a\nb', 'auth')]) {
      for (final speech in <TranscriptionProvider>[
        DeepgramTranscriptionProvider(apiKey: () async => key, client: client),
        AssemblyAiTranscriptionProvider(
          apiKey: () async => key,
          client: client,
        ),
      ]) {
        addTearDown(speech.close);
        await expectLater(
          speech.start(_input(), const TranscriptionOptions()),
          throwsA(isA<ProviderFailure>().having((e) => e.code, 'code', code)),
        );
      }
    }
    expect(sent, 0);
  });
}
