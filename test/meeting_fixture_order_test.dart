import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

import '../example/src/fixtures.dart';

const _firstSource = '我们什么时候发布？';
const _secondSource = '周五下午。';
const _firstTarget = 'When do we launch?';
const _secondTarget = 'Friday afternoon.';

final Uri _translateUri = Uri.https(
  'api.cognitive.microsofttranslator.com',
  '/translate',
  const {'api-version': '3.0', 'to': 'en'},
);

final Matcher _invalidRequest = throwsA(
  isA<ProviderFailure>()
      .having((e) => e.code, 'code', 'invalid_request')
      .having((e) => e.retryable, 'retryable', false),
);

AzureTranslationProvider _translator() {
  final client = meetingClient();
  addTearDown(client.close);
  final translator = AzureTranslationProvider(
    apiKey: demoKey,
    region: () async => 'global',
    client: client,
  );
  addTearDown(translator.close);
  return translator;
}

TranslationRequest _request(List<String> texts) => TranslationRequest(
  recordId: 'demo-recording',
  sourceVersion: 'v1',
  targetLanguage: 'en',
  segments: [
    for (var i = 0; i < texts.length; i++)
      TranslationSegment(id: 'seg-$i', text: texts[i]),
  ],
);

Future<http.Response> _postTranslate(http.Client client, Object body) =>
    client.post(
      _translateUri,
      headers: const {'content-type': 'application/json; charset=utf-8'},
      body: body,
    );

void main() {
  group('meetingClient /translate', () {
    test(
      'preserves quick-start transcription and translation output',
      () async {
        final client = meetingClient();
        addTearDown(client.close);
        final speech = DeepgramTranscriptionProvider(
          apiKey: demoKey,
          client: client,
        );
        addTearDown(speech.close);
        final translator = AzureTranslationProvider(
          apiKey: demoKey,
          region: () async => 'global',
          client: client,
        );
        addTearDown(translator.close);

        final audio = demoAudio();
        final job = await speech.start(audio, const TranscriptionOptions());
        final update = await speech.read(job);
        final source = update.result!.segments;
        final translation = await translator.translate(
          TranslationRequest(
            recordId: audio.recordId,
            sourceVersion: 'draft-1',
            targetLanguage: 'en',
            segments: [
              for (final line in source)
                TranslationSegment(id: line.id, text: line.text),
            ],
          ),
        );

        expect(source.map((s) => s.text), [_firstSource, _secondSource]);
        expect(source.map((s) => s.start.inSeconds), [0, 3]);
        expect(translation.segments.map((s) => s.id), source.map((s) => s.id));
        expect(translation.segments.map((s) => s.text), [
          _firstTarget,
          _secondTarget,
        ]);
      },
    );

    test('translates a single known segment', () async {
      final translator = _translator();

      final first = await translator.translate(_request(const [_firstSource]));
      expect(first.segments.map((s) => s.id), ['seg-0']);
      expect(first.segments.map((s) => s.text), [_firstTarget]);

      final second = await translator.translate(
        _request(const [_secondSource]),
      );
      expect(second.segments.map((s) => s.id), ['seg-0']);
      expect(second.segments.map((s) => s.text), [_secondTarget]);
    });

    test('translates repeated known segments in request order', () async {
      final translator = _translator();

      final doubled = await translator.translate(
        _request(const [_secondSource, _secondSource]),
      );
      expect(doubled.segments.map((s) => s.id), ['seg-0', 'seg-1']);
      expect(doubled.segments.map((s) => s.text), [
        _secondTarget,
        _secondTarget,
      ]);

      final repeated = await translator.translate(
        _request(const [_firstSource, _secondSource, _firstSource]),
      );
      expect(repeated.segments.map((s) => s.id), ['seg-0', 'seg-1', 'seg-2']);
      expect(repeated.segments.map((s) => s.text), [
        _firstTarget,
        _secondTarget,
        _firstTarget,
      ]);
    });

    test('translates reversed known segments in request order', () async {
      final translator = _translator();

      final reversed = await translator.translate(
        _request(const [_secondSource, _firstSource]),
      );
      expect(reversed.segments.map((s) => s.id), ['seg-0', 'seg-1']);
      expect(reversed.segments.map((s) => s.text), [
        _secondTarget,
        _firstTarget,
      ]);
    });

    test('rejects unknown source text', () async {
      final translator = _translator();

      await expectLater(
        translator.translate(_request(const ['未知演示文本'])),
        _invalidRequest,
      );
      await expectLater(
        translator.translate(_request(const [_firstSource, '未知演示文本'])),
        _invalidRequest,
      );

      final client = meetingClient();
      addTearDown(client.close);
      final response = await _postTranslate(
        client,
        jsonEncode([
          {'Text': '未知演示文本'},
        ]),
      );
      expect(response.statusCode, 400);
    });

    test('rejects empty translation payloads', () async {
      final client = meetingClient();
      addTearDown(client.close);

      for (final body in [
        '',
        '   ',
        '[]',
        jsonEncode([
          {'Text': ''},
        ]),
        jsonEncode([
          {'Text': '   '},
        ]),
      ]) {
        final response = await _postTranslate(client, body);
        expect(response.statusCode, 400, reason: 'body: $body');
      }
    });

    test('rejects malformed translation payloads', () async {
      final client = meetingClient();
      addTearDown(client.close);

      final malformedBodies = <Object>[
        '{not-json',
        <int>[0xFF, 0xFE],
        jsonEncode({'Text': _secondSource}),
        jsonEncode([_secondSource]),
        jsonEncode([null]),
        jsonEncode([<String, Object?>{}]),
        jsonEncode([
          {'text': _secondSource},
        ]),
        jsonEncode([
          {'Text': null},
        ]),
        jsonEncode([
          {'Text': 123},
        ]),
        jsonEncode([
          {'Text': _secondSource, 'extra': true},
        ]),
      ];

      for (final body in malformedBodies) {
        final response = await _postTranslate(client, body);
        expect(response.statusCode, 400, reason: 'body: $body');
      }
    });
  });
}
