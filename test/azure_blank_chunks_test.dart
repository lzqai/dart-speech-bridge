import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

http.Client _mock(Future<http.Response> Function(http.Request) handler) {
  final client = MockClient(handler);
  addTearDown(client.close);
  return client;
}

AzureTranslationProvider _azure(
  http.Client client, {
  Future<String> Function()? apiKey,
}) {
  final provider = AzureTranslationProvider(
    apiKey: apiKey ?? () async => 'fixture-key',
    region: () async => 'global',
    client: client,
  );
  addTearDown(provider.close);
  return provider;
}

List<String> _requestTexts(http.Request request) {
  final decoded = jsonDecode(utf8.decode(request.bodyBytes)) as List<dynamic>;
  return [
    for (final item in decoded.cast<Map<String, dynamic>>())
      item['Text'] as String,
  ];
}

http.Response _azureResponse(List<String> translations) => http.Response.bytes(
  utf8.encode(
    jsonEncode([
      for (final text in translations)
        {
          'translations': [
            {'text': text, 'to': 'en'},
          ],
        },
    ]),
  ),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

String _translated(String text) => '[en:$text]';

Matcher _fails(String code) => throwsA(
  isA<ProviderFailure>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.retryable, 'retryable', isFalse),
);

bool _hasUnpairedSurrogate(String text) {
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= text.length) return true;
      final next = text.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) return true;
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

void _expectValidBatches(List<List<String>> sentBatches) {
  for (final batch in sentBatches) {
    expect(batch, isNotEmpty);
    expect(batch.length, lessThanOrEqualTo(1000));
    var totalCodeUnits = 0;
    for (final text in batch) {
      expect(text.trim(), isNotEmpty);
      expect(_hasUnpairedSurrogate(text), isFalse);
      totalCodeUnits += text.length;
    }
    expect(totalCodeUnits, lessThanOrEqualTo(50000));
  }
}

void main() {
  group('AzureTranslationProvider blank chunk regression', () {
    test(
      'omits trailing blank chunk after 50,000 code units and translates body',
      () async {
        final sentBatches = <List<String>>[];
        final body = 'A' * 50000;
        final provider = _azure(
          _mock((request) async {
            final texts = _requestTexts(request);
            sentBatches.add(texts);
            return _azureResponse([for (final t in texts) _translated(t)]);
          }),
        );

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'rec-tail-blank',
            sourceVersion: 'v1',
            targetLanguage: 'en',
            segments: [TranslationSegment(id: 'seg-1', text: '$body ')],
          ),
        );

        _expectValidBatches(sentBatches);
        expect(sentBatches, [
          [body],
        ]);
        expect(result.segments.map((s) => s.id), ['seg-1']);
        expect(result.segments.single.text, '${_translated(body)} ');
      },
    );

    test(
      'preserves leading and middle blank chunks verbatim in exact positions',
      () async {
        final sentBatches = <List<String>>[];
        final leadSpaces = ' ' * 50000;
        final bodyA = 'A' * 50000;
        final midBlank = ' \t\n\u3000' * 12500;
        final provider = _azure(
          _mock((request) async {
            final texts = _requestTexts(request);
            sentBatches.add(texts);
            return _azureResponse([for (final t in texts) _translated(t)]);
          }),
        );

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'rec-lead-mid-blank',
            sourceVersion: 'v2',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(id: 'seg-lead', text: '${leadSpaces}alpha'),
              TranslationSegment(id: 'seg-mid', text: '$bodyA${midBlank}omega'),
              const TranslationSegment(id: 'seg-blank', text: ' \r\n\u00A0'),
            ],
          ),
        );

        _expectValidBatches(sentBatches);
        expect(sentBatches, [
          ['alpha'],
          [bodyA],
          ['omega'],
        ]);
        expect(result.segments.map((s) => s.id), [
          'seg-lead',
          'seg-mid',
          'seg-blank',
        ]);
        expect(result.segments.map((s) => s.text), [
          '$leadSpaces${_translated('alpha')}',
          '${_translated(bodyA)}$midBlank${_translated('omega')}',
          ' \r\n\u00A0',
        ]);
      },
    );

    test(
      'preserves mixed multi-segment order and IDs across batches',
      () async {
        final sentBatches = <List<String>>[];
        final blockB = 'B' * 50000;
        final blockC = 'C' * 50000;
        final blockD = 'D' * 50000;
        final blankBlock = ' ' * 50000;
        final provider = _azure(
          _mock((request) async {
            final texts = _requestTexts(request);
            sentBatches.add(texts);
            return _azureResponse([for (final t in texts) _translated(t)]);
          }),
        );

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'rec-mixed-order',
            sourceVersion: 'v3',
            targetLanguage: 'en',
            segments: [
              const TranslationSegment(id: 'id-blank-start', text: ' \n '),
              TranslationSegment(id: 'id-long-tail', text: '$blockB\t '),
              const TranslationSegment(id: 'id-empty', text: ''),
              TranslationSegment(
                id: 'id-multi-chunk',
                text: '$blockC$blankBlock$blockD \n',
              ),
              const TranslationSegment(id: 'id-end', text: 'final-line'),
            ],
          ),
        );

        _expectValidBatches(sentBatches);
        expect(sentBatches, [
          [blockB],
          [blockC],
          [blockD],
          ['final-line'],
        ]);
        expect(result.segments.map((s) => s.id), [
          'id-blank-start',
          'id-long-tail',
          'id-empty',
          'id-multi-chunk',
          'id-end',
        ]);
        expect(result.segments.map((s) => s.text), [
          ' \n ',
          '${_translated(blockB)}\t ',
          '',
          '${_translated(blockC)}$blankBlock${_translated(blockD)} \n',
          _translated('final-line'),
        ]);
      },
    );

    test('still rejects malicious empty or blank translations', () async {
      for (final malicious in ['', '   \t\n']) {
        final provider = _azure(
          _mock((_) async => _azureResponse([malicious])),
        );
        await expectLater(
          provider.translate(
            const TranslationRequest(
              recordId: 'rec-malicious-single',
              sourceVersion: 'v4',
              targetLanguage: 'en',
              segments: [TranslationSegment(id: 'seg-1', text: 'hello')],
            ),
          ),
          _fails('invalid_response'),
        );
      }

      final body = 'A' * 50000;
      final singleSent = <List<String>>[];
      final singleProvider = _azure(
        _mock((request) async {
          singleSent.add(_requestTexts(request));
          return _azureResponse(['   ']);
        }),
      );
      await expectLater(
        singleProvider.translate(
          TranslationRequest(
            recordId: 'rec-malicious-tail',
            sourceVersion: 'v4',
            targetLanguage: 'en',
            segments: [TranslationSegment(id: 'seg-1', text: '$body ')],
          ),
        ),
        _fails('invalid_response'),
      );
      expect(singleSent, [
        [body],
      ]);

      final multiSent = <List<String>>[];
      var batchIndex = 0;
      final multiProvider = _azure(
        _mock((request) async {
          final texts = _requestTexts(request);
          multiSent.add(texts);
          final reply = batchIndex == 0
              ? [for (final t in texts) _translated(t)]
              : [''];
          batchIndex++;
          return _azureResponse(reply);
        }),
      );
      await expectLater(
        multiProvider.translate(
          TranslationRequest(
            recordId: 'rec-malicious-multi',
            sourceVersion: 'v4',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(id: 'seg-1', text: '$body${' ' * 50000}tail'),
            ],
          ),
        ),
        _fails('invalid_response'),
      );
      expect(multiSent, [
        [body],
        ['tail'],
      ]);
    });

    test(
      'keeps emoji surrogate pairs intact across boundaries with blank chunks',
      () async {
        final sentBatches = <List<String>>[];
        final prefix49998 = 'A' * 49998;
        final prefix49999 = 'A' * 49999;
        final leadSpaces49999 = ' ' * 49999;
        final body49998 = 'B' * 49998;
        final provider = _azure(
          _mock((request) async {
            final texts = _requestTexts(request);
            sentBatches.add(texts);
            return _azureResponse([for (final t in texts) _translated(t)]);
          }),
        );

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'rec-unicode-boundary',
            sourceVersion: 'v5',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(
                id: 'seg-exact-emoji',
                text: '$prefix49998🌍 \n',
              ),
              TranslationSegment(
                id: 'seg-leading-backoff',
                text: '$leadSpaces49999🌍',
              ),
              TranslationSegment(
                id: 'seg-straddle-tail',
                text: '$prefix49999🌍$body49998 ',
              ),
            ],
          ),
        );

        _expectValidBatches(sentBatches);
        expect(sentBatches, [
          ['$prefix49998🌍'],
          ['🌍'],
          [prefix49999],
          ['🌍$body49998'],
        ]);
        expect(result.segments.map((s) => s.id), [
          'seg-exact-emoji',
          'seg-leading-backoff',
          'seg-straddle-tail',
        ]);
        expect(result.segments.map((s) => s.text), [
          '${_translated('$prefix49998🌍')} \n',
          '$leadSpaces49999${_translated('🌍')}',
          '${_translated(prefix49999)}${_translated('🌍$body49998')} ',
        ]);
      },
    );

    test(
      'enforces batch character, element, and total limits with blank chunks',
      () async {
        final charBatches = <List<String>>[];
        final leadSpaces = ' ' * 50000;
        final fill49999 = 'Y' * 49999;
        final charProvider = _azure(
          _mock((request) async {
            final texts = _requestTexts(request);
            charBatches.add(texts);
            return _azureResponse([for (final t in texts) _translated(t)]);
          }),
        );
        final charResult = await charProvider.translate(
          TranslationRequest(
            recordId: 'rec-char-boundary',
            sourceVersion: 'v6',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(id: 'seg-0', text: '${leadSpaces}X'),
              TranslationSegment(id: 'seg-1', text: fill49999),
              const TranslationSegment(id: 'seg-2', text: 'Z'),
            ],
          ),
        );
        _expectValidBatches(charBatches);
        expect(charBatches, [
          ['X', fill49999],
          ['Z'],
        ]);
        expect(charResult.segments.map((s) => s.text), [
          '$leadSpaces${_translated('X')}',
          _translated(fill49999),
          _translated('Z'),
        ]);

        final elemBatches = <List<String>>[];
        final elemProvider = _azure(
          _mock((request) async {
            final texts = _requestTexts(request);
            elemBatches.add(texts);
            return _azureResponse([for (final t in texts) _translated(t)]);
          }),
        );
        final elemSegments = [
          for (var i = 0; i < 500; i++)
            TranslationSegment(id: 'a-$i', text: 'v$i'),
          const TranslationSegment(id: 'blank-mid', text: ' '),
          for (var i = 500; i < 1001; i++)
            TranslationSegment(id: 'a-$i', text: 'v$i'),
        ];
        final elemResult = await elemProvider.translate(
          TranslationRequest(
            recordId: 'rec-element-boundary',
            sourceVersion: 'v6',
            targetLanguage: 'en',
            segments: elemSegments,
          ),
        );
        _expectValidBatches(elemBatches);
        expect(elemBatches.map((b) => b.length), [1000, 1]);
        expect(elemResult.segments.length, 1002);
        expect(elemResult.segments[500].id, 'blank-mid');
        expect(elemResult.segments[500].text, ' ');
        expect(elemResult.segments[0].text, _translated('v0'));
        expect(elemResult.segments[1001].id, 'a-1000');
        expect(elemResult.segments[1001].text, _translated('v1000'));

        var keyReads = 0;
        var calls = 0;
        final fullChunk = 'A' * 50000;
        final limitProvider = _azure(
          _mock((_) async {
            calls++;
            return _azureResponse(['unused']);
          }),
          apiKey: () async {
            keyReads++;
            return 'fixture-key';
          },
        );
        await expectLater(
          limitProvider.translate(
            TranslationRequest(
              recordId: 'rec-total-limit',
              sourceVersion: 'v6',
              targetLanguage: 'en',
              segments: [
                for (var i = 0; i < 128; i++)
                  TranslationSegment(id: 'seg-$i', text: fullChunk),
                const TranslationSegment(id: 'seg-overflow', text: 'B'),
              ],
            ),
          ),
          _fails('invalid_request'),
        );
        expect(keyReads, 0);
        expect(calls, 0);

        final blankResult = await limitProvider.translate(
          const TranslationRequest(
            recordId: 'rec-all-blank',
            sourceVersion: 'v6',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(id: 'b-0', text: ''),
              TranslationSegment(id: 'b-1', text: '  \n\t'),
            ],
          ),
        );
        expect(keyReads, 0);
        expect(calls, 0);
        expect(blankResult.segments.map((s) => s.id), ['b-0', 'b-1']);
        expect(blankResult.segments.map((s) => s.text), ['', '  \n\t']);
      },
    );
  });
}
