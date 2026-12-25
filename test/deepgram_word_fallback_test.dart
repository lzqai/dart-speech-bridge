import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

const _options = TranscriptionOptions();

AudioInput _audio() => AudioInput(
  recordId: 'record-1',
  fileName: 'fixture.wav',
  mimeType: 'audio/wav',
  bytes: Uint8List.fromList([82, 73, 70, 70]),
);

Duration _ms(int value) => Duration(milliseconds: value);

DeepgramTranscriptionProvider _provider(
  List<Map<String, Object?>> words,
  void Function() onRequest,
) {
  final client = MockClient((_) async {
    onRequest();
    final body = {
      'metadata': {'request_id': 'req-1'},
      'results': {
        'channels': [
          {
            'alternatives': [
              {'transcript': 'fallback', 'words': words},
            ],
          },
        ],
      },
    };
    return http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
  addTearDown(client.close);
  final provider = DeepgramTranscriptionProvider(
    apiKey: () async => 'fixture',
    client: client,
  );
  addTearDown(provider.close);
  return provider;
}

void main() {
  test(
    'Deepgram words fall back only for absent, null or blank punctuation',
    () async {
      var calls = 0;
      final provider = _provider([
        {
          'word': 'hi',
          'punctuated_word': ' Hi, ',
          'start': 0.1,
          'end': 0.4,
          'speaker': 0,
        },
        {
          'word': ' world ',
          'punctuated_word': '',
          'start': 0.5,
          'end': 0.9,
          'speaker': 1,
        },
        {'word': 'again', 'punctuated_word': ' \t\n ', 'start': 1, 'end': 1.5},
        {
          'word': 'ok',
          'punctuated_word': null,
          'start': 1.6,
          'end': 2,
          'speaker': 2,
        },
        {'word': 'done', 'start': 2.1, 'end': 2.5},
      ], () => calls++);

      final job = await provider.start(_audio(), _options);
      expect(calls, 1);
      expect(
        job.result!.segments.map(
          (s) => (s.id, s.text, s.start, s.end, s.speakerId),
        ),
        [
          ('deepgram:req-1:0', 'Hi,', _ms(100), _ms(400), '0'),
          ('deepgram:req-1:1', 'world', _ms(500), _ms(900), '1'),
          ('deepgram:req-1:2', 'again', _ms(1000), _ms(1500), null),
          ('deepgram:req-1:3', 'ok', _ms(1600), _ms(2000), '2'),
          ('deepgram:req-1:4', 'done', _ms(2100), _ms(2500), null),
        ],
      );
    },
  );

  test('Deepgram words reject wrong types or empty word pairs', () async {
    const invalidWords = <Map<String, Object?>>[
      {'word': 'raw', 'punctuated_word': 123},
      {'word': 'raw', 'punctuated_word': true},
      {
        'word': 'raw',
        'punctuated_word': ['raw'],
      },
      {'word': 'raw', 'punctuated_word': <String, Object?>{}},
      {'word': 123, 'punctuated_word': ''},
      {
        'word': ['raw'],
        'punctuated_word': '  ',
      },
      {'word': true, 'punctuated_word': null},
      {'word': 42},
      {'word': '', 'punctuated_word': ''},
      {'word': ' \t ', 'punctuated_word': ' \n '},
      {'word': null, 'punctuated_word': ''},
      {'word': '  ', 'punctuated_word': null},
      {},
    ];
    final invalid = throwsA(
      isA<ProviderFailure>()
          .having((e) => e.code, 'code', 'invalid_response')
          .having((e) => e.retryable, 'retryable', isFalse)
          .having((e) => e.submissionUnknown, 'submissionUnknown', isTrue),
    );
    for (final word in invalidWords) {
      var calls = 0;
      final provider = _provider([
        {'start': 0, 'end': 1, ...word},
      ], () => calls++);
      await expectLater(provider.start(_audio(), _options), invalid);
      expect(calls, 1);
    }
  });
}
