import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

const _privateText = 'synthetic-private-detail';
const _options = TranscriptionOptions();

typedef _PayloadBuilder = Map<String, Object?> Function({
  required Object? start,
  required Object? end,
  String text,
});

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

DeepgramTranscriptionProvider _provider(
  Future<http.Response> Function(http.Request) handler,
) {
  final provider = DeepgramTranscriptionProvider(
    apiKey: () async => 'fixture',
    client: _mock(handler),
  );
  addTearDown(provider.close);
  return provider;
}

Matcher _failsInvalidResponse() => throwsA(
  isA<ProviderFailure>()
      .having((e) => e.code, 'code', 'invalid_response')
      .having((e) => e.retryable, 'retryable', isFalse)
      .having((e) => e.submissionUnknown, 'submissionUnknown', isTrue)
      .having(
        (e) => e.toString(),
        'public error message',
        isNot(contains(_privateText)),
      ),
);

Map<String, Object?> _utterancesPayload({
  required Object? start,
  required Object? end,
  String text = 'Hello',
}) => {
  'metadata': {'request_id': 'request-1'},
  'results': {
    'utterances': [
      {'transcript': text, 'start': start, 'end': end, 'speaker': 0},
    ],
  },
};

Map<String, Object?> _wordsPayload({
  required Object? start,
  required Object? end,
  String text = 'Hello',
}) => {
  'metadata': {'request_id': 'request-1'},
  'results': {
    'channels': [
      {
        'alternatives': [
          {
            'transcript': text,
            'words': [
              {
                'word': 'fallback',
                'punctuated_word': text,
                'start': start,
                'end': end,
                'speaker': 1,
              },
            ],
          },
        ],
      },
    ],
  },
};

Map<String, Object?> _sentencesPayload({
  required Object? start,
  required Object? end,
  String text = 'Hello.',
}) => {
  'metadata': {'request_id': 'request-1'},
  'results': {
    'channels': [
      {
        'alternatives': [
          {
            'transcript': text,
            'paragraphs': {
              'paragraphs': [
                {
                  'speaker': 2,
                  'sentences': [
                    {'text': text, 'start': start, 'end': end},
                  ],
                },
              ],
            },
          },
        ],
      },
    ],
  },
};

const List<({String name, _PayloadBuilder build, String speaker})> _paths = [
  (name: 'utterances', build: _utterancesPayload, speaker: '0'),
  (name: 'channel words', build: _wordsPayload, speaker: '1'),
  (name: 'paragraph sentences', build: _sentencesPayload, speaker: '2'),
];

void main() {
  group('Deepgram time ordering', () {
    for (final path in _paths) {
      test('rejects sub-microsecond reversed order in ${path.name}', () async {
        const reversedCases = <(double, double)>[
          (1.0000004, 1.0000001),
          (0.0000004, 0.0000001),
          (1.0000004, 0.9999996),
        ];
        for (final (start, end) in reversedCases) {
          var calls = 0;
          final provider = _provider((_) async {
            calls++;
            return _json(
              path.build(start: start, end: end, text: _privateText),
            );
          });
          await expectLater(
            provider.start(_audio(), _options),
            _failsInvalidResponse(),
          );
          expect(calls, 1);
        }
      });

      test(
        'accepts forward same-microsecond segment in ${path.name}',
        () async {
          var calls = 0;
          final provider = _provider((_) async {
            calls++;
            return _json(
              path.build(start: 1.0000001, end: 1.0000004, text: '  Hello  '),
            );
          });
          final job = await provider.start(
            _audio(),
            const TranscriptionOptions(language: 'en-US'),
          );
          expect(calls, 1);
          expect(job.id, 'request-1');
          expect(job.provider, 'deepgram');
          expect(job.result!.language, 'en-US');
          final segment = job.result!.segments.single;
          expect(segment.id, 'deepgram:request-1:0');
          expect(segment.text, 'Hello');
          expect(segment.start, const Duration(microseconds: 1000000));
          expect(segment.end, const Duration(microseconds: 1000000));
          expect(segment.speakerId, path.speaker);

          final update = await provider.read(job);
          expect(update.status, ProviderJobStatus.succeeded);
          expect(update.result, same(job.result));
          expect(calls, 1);
        },
      );

      test('accepts equal timestamps in ${path.name}', () async {
        const equalCases = <(num, num, Duration)>[
          (0, 0, Duration.zero),
          (1, 1.0, Duration(seconds: 1)),
          (1.0000004, 1.0000004, Duration(microseconds: 1000000)),
          (9007199254, 9007199254, Duration(seconds: 9007199254)),
        ];
        for (final (start, end, expected) in equalCases) {
          final provider = _provider(
            (_) async => _json(path.build(start: start, end: end)),
          );
          final job = await provider.start(_audio(), _options);
          final segment = job.result!.segments.single;
          expect(segment.start, expected);
          expect(segment.end, expected);
        }
      });

      test('rejects invalid raw bounds and types in ${path.name}', () async {
        const invalidCases = <(Object?, Object?)>[
          (-0.0000001, 0),
          (0, -0.0000001),
          (9007199255, 9007199255),
          (0, 9007199254.1),
          ('1.0', 2.0),
          (1.0, null),
        ];
        for (final (start, end) in invalidCases) {
          final provider = _provider(
            (_) async =>
                _json(path.build(start: start, end: end, text: _privateText)),
          );
          await expectLater(
            provider.start(_audio(), _options),
            _failsInvalidResponse(),
          );
        }
      });
    }

    test(
      'rejects reversed sub-microsecond item after a valid segment',
      () async {
        final provider = _provider(
          (_) async => _json({
            'metadata': {'request_id': 'request-1'},
            'results': {
              'utterances': [
                {'transcript': 'Valid', 'start': 0.0, 'end': 0.5, 'speaker': 0},
                {
                  'transcript': _privateText,
                  'start': 1.0000004,
                  'end': 1.0000001,
                  'speaker': 0,
                },
              ],
            },
          }),
        );
        await expectLater(
          provider.start(_audio(), _options),
          _failsInvalidResponse(),
        );
      },
    );

    test(
      'preserves request parameters and response semantics on short segments',
      () async {
        late http.Request captured;
        final provider = _provider((request) async {
          captured = request;
          return _json(
            _utterancesPayload(start: 1.0000001, end: 1.0000004, text: 'Short'),
          );
        });
        final job = await provider.start(
          _audio(),
          const TranscriptionOptions(
            language: 'en-US',
            model: 'nova-2',
            detailLevel: TranscriptionDetailLevel.detailed,
          ),
        );
        expect(captured.method, 'POST');
        expect(captured.url.scheme, 'https');
        expect(captured.url.host, 'api.deepgram.com');
        expect(captured.url.path, '/v1/listen');
        expect(captured.url.queryParameters, {
          'model': 'nova-2',
          'language': 'en-US',
          'utterances': 'true',
          'diarize_model': 'latest',
          'smart_format': 'true',
          'filler_words': 'true',
        });
        expect(captured.followRedirects, isFalse);
        expect(captured.headers['authorization'], 'Token fixture');
        expect(captured.headers['content-type'], 'audio/wav');
        expect(captured.bodyBytes, [82, 73, 70, 70]);

        expect(job.id, 'request-1');
        expect(job.provider, 'deepgram');
        expect(job.result!.language, 'en-US');
        final segment = job.result!.segments.single;
        expect(segment.text, 'Short');
        expect(segment.start, const Duration(seconds: 1));
        expect(segment.end, const Duration(seconds: 1));
        expect(segment.speakerId, '0');
      },
    );
  });
}
