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

http.Response _json(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Matcher _fails(String code) => throwsA(
  isA<ProviderFailure>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.retryable, 'retryable', isFalse)
      .having((e) => e.submissionUnknown, 'submissionUnknown', isFalse),
);

GeminiTranslationProvider _gemini(
  http.Response Function(String, List<Map<String, dynamic>>) reply,
) {
  final provider = GeminiTranslationProvider(
    apiKey: () async => 'fixture-key',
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

http.Response _reply(
  String version,
  List<Map<String, dynamic>> entries,
  String Function(Map<String, dynamic>) translate,
) {
  final content = jsonEncode({
    'sourceVersion': version,
    'segments': [
      for (final e in entries) {'id': e['id'], 'text': translate(e)},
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

String _translateEntry(Map<String, dynamic> entry) {
  final text = entry['text'] as String;
  if (text.trim().isEmpty) return text;
  return 'TR<$text>';
}

bool _hasUnpairedSurrogate(String value) {
  final units = value.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= units.length) return true;
      final next = units[i + 1];
      if (next < 0xDC00 || next > 0xDFFF) return true;
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

void main() {
  group('Gemini blank split chunks', () {
    test(
      'skips a middle blank chunk without losing it and translates non-blank',
      () async {
        final partA = 'A' * 4000;
        final blank = ' ' * 4000;
        final sent = <String>[];
        final provider = _gemini((version, entries) {
          for (final entry in entries) {
            sent.add(entry['text'] as String);
          }
          return _reply(version, entries, _translateEntry);
        });

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'record-middle',
            sourceVersion: 'v1',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(id: 'seg-middle', text: '$partA${blank}B'),
            ],
          ),
        );

        expect(sent, [partA, 'B']);
        expect(sent.every((s) => s.trim().isNotEmpty), isTrue);
        expect(result.segments.map((s) => s.id), ['seg-middle']);
        expect(result.segments.single.text, 'TR<$partA>${blank}TR<B>');
      },
    );

    test(
      'preserves leading, repeated, and trailing blank chunks across batches',
      () async {
        final leadingBlank = ' ' * 4000;
        final partL = 'L' * 4000;
        final partM = 'M' * 4000;
        final doubleBlank = ' ' * 8000;
        final partN = 'N' * 3000;
        final partR = 'R' * 4000;
        final trailingBlank = '\n\t ' * 1000;
        final batches = <List<String>>[];
        final provider = _gemini((version, entries) {
          batches.add([for (final e in entries) e['text'] as String]);
          return _reply(version, entries, _translateEntry);
        });

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'record-edges',
            sourceVersion: 'v2',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(
                id: 'seg-leading',
                text: '$leadingBlank$partL',
              ),
              TranslationSegment(
                id: 'seg-multi',
                text: '$partM$doubleBlank$partN',
              ),
              TranslationSegment(
                id: 'seg-trailing',
                text: '$partR$trailingBlank',
              ),
            ],
          ),
        );

        final sent = [for (final batch in batches) ...batch];
        expect(batches.length, 4);
        expect(sent, [partL, partM, partN, partR]);
        expect(sent.every((s) => s.trim().isNotEmpty), isTrue);
        expect(result.segments.map((s) => s.id), [
          'seg-leading',
          'seg-multi',
          'seg-trailing',
        ]);
        expect(result.segments.map((s) => s.text), [
          '${leadingBlank}TR<$partL>',
          'TR<$partM>${doubleBlank}TR<$partN>',
          'TR<$partR>$trailingBlank',
        ]);
      },
    );

    test(
      'preserves mixed multi-segment order and private IDs across batches',
      () async {
        final partA = 'A' * 4000;
        final blank = ' ' * 4000;
        final partB = 'B' * 3000;
        final partC = 'C' * 4000;
        final tags = <String>{};
        final batches = <List<String>>[];
        final provider = _gemini((version, entries) {
          expect(tags.add(version), isTrue);
          final encoded = jsonEncode(entries);
          for (var i = 0; i < 6; i++) {
            expect(encoded, isNot(contains('private-seg-$i')));
          }
          batches.add([for (final e in entries) e['text'] as String]);
          return _reply(version, entries, _translateEntry);
        });

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'record-mixed',
            sourceVersion: 'v3',
            targetLanguage: 'en',
            segments: [
              const TranslationSegment(id: 'private-seg-0', text: '   \t'),
              const TranslationSegment(id: 'private-seg-1', text: 'head'),
              TranslationSegment(
                id: 'private-seg-2',
                text: '$partA$blank$partB',
              ),
              const TranslationSegment(id: 'private-seg-3', text: '\n\n'),
              TranslationSegment(
                id: 'private-seg-4',
                text: '$blank$partC$blank',
              ),
              const TranslationSegment(id: 'private-seg-5', text: 'tail'),
            ],
          ),
        );

        final sent = [for (final batch in batches) ...batch];
        expect(batches.length, 3);
        expect(tags.length, 3);
        expect(sent, ['head', partA, partB, partC, 'tail']);
        expect(sent.every((s) => s.trim().isNotEmpty), isTrue);
        expect(result.segments.map((s) => s.id), [
          'private-seg-0',
          'private-seg-1',
          'private-seg-2',
          'private-seg-3',
          'private-seg-4',
          'private-seg-5',
        ]);
        expect(result.segments.map((s) => s.text), [
          '   \t',
          'TR<head>',
          'TR<$partA>${blank}TR<$partB>',
          '\n\n',
          '${blank}TR<$partC>$blank',
          'TR<tail>',
        ]);
      },
    );

    test(
      'preserves order when a split segment crosses the 32-segment batch cap',
      () async {
        final partA = 'A' * 4000;
        final blank = ' ' * 4000;
        final batches = <List<String>>[];
        final provider = _gemini((version, entries) {
          batches.add([for (final e in entries) e['text'] as String]);
          return _reply(version, entries, _translateEntry);
        });

        final segments = [
          for (var i = 0; i < 31; i++)
            TranslationSegment(id: 'short-$i', text: 'item-$i'),
          TranslationSegment(id: 'split-31', text: '$partA${blank}B'),
          const TranslationSegment(id: 'tail-32', text: 'end'),
        ];

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'record-batch-cap',
            sourceVersion: 'v4',
            targetLanguage: 'en',
            segments: segments,
          ),
        );

        final sent = [for (final batch in batches) ...batch];
        expect(batches.length, 2);
        expect(batches[0].length, 32);
        expect(batches[1].length, 2);
        expect(sent.every((s) => s.trim().isNotEmpty), isTrue);
        expect(result.segments.length, 33);
        expect(result.segments.map((s) => s.id), [
          for (var i = 0; i < 31; i++) 'short-$i',
          'split-31',
          'tail-32',
        ]);
        expect(result.segments[0].text, 'TR<item-0>');
        expect(result.segments[30].text, 'TR<item-30>');
        expect(result.segments[31].text, 'TR<$partA>${blank}TR<B>');
        expect(result.segments[32].text, 'TR<end>');
      },
    );

    test(
      'still rejects malicious empty or whitespace-only translations',
      () async {
        for (final badReply in ['', '   ', '\n\t']) {
          final provider = _gemini(
            (version, entries) => _reply(version, entries, (_) => badReply),
          );
          await expectLater(
            provider.translate(
              const TranslationRequest(
                recordId: 'record-malicious-single',
                sourceVersion: 'v5',
                targetLanguage: 'en',
                segments: [TranslationSegment(id: 'seg-1', text: 'Hello')],
              ),
            ),
            _fails('invalid_response'),
          );
        }

        final partA = 'A' * 4000;
        final blank = ' ' * 4000;
        final partB = 'B' * 3000;
        var batchCalls = 0;
        final provider = _gemini((version, entries) {
          batchCalls++;
          return _reply(
            version,
            entries,
            (entry) => batchCalls == 2 ? ' \t\n ' : _translateEntry(entry),
          );
        });

        await expectLater(
          provider.translate(
            TranslationRequest(
              recordId: 'record-malicious-split',
              sourceVersion: 'v6',
              targetLanguage: 'en',
              segments: [
                TranslationSegment(id: 'seg-split', text: '$partA$blank$partB'),
              ],
            ),
          ),
          _fails('invalid_response'),
        );
        expect(batchCalls, 2);
      },
    );

    test(
      'keeps emoji and multi-byte Unicode intact across split boundaries',
      () async {
        final prefix3998 = 'A' * 3998;
        final spaces3996 = ' ' * 3996;
        final blank4000 = ' ' * 4000;
        final prefix3996 = 'A' * 3996;
        final ideographic1333 = '\u3000' * 1333;
        final ideographic1334 = '\u3000' * 1334;
        final sent = <String>[];
        final provider = _gemini((version, entries) {
          for (final entry in entries) {
            sent.add(entry['text'] as String);
          }
          return _reply(version, entries, _translateEntry);
        });

        final result = await provider.translate(
          TranslationRequest(
            recordId: 'record-unicode',
            sourceVersion: 'v7',
            targetLanguage: 'en',
            segments: [
              TranslationSegment(
                id: 'seg-emoji-overflow',
                text: '$prefix3998🌍$spaces3996$blank4000🚀',
              ),
              TranslationSegment(
                id: 'seg-emoji-ideographic',
                text: '$prefix3996🌍$ideographic1334语🚀',
              ),
            ],
          ),
        );

        expect(sent, [
          prefix3998,
          '🌍$spaces3996',
          '🚀',
          '$prefix3996🌍',
          '\u3000语🚀',
        ]);
        expect(sent.every((s) => s.trim().isNotEmpty), isTrue);
        expect(sent.every((s) => !_hasUnpairedSurrogate(s)), isTrue);
        expect(result.segments.map((s) => s.id), [
          'seg-emoji-overflow',
          'seg-emoji-ideographic',
        ]);
        expect(
          result.segments[0].text,
          'TR<$prefix3998>TR<🌍$spaces3996>${blank4000}TR<🚀>',
        );
        expect(
          result.segments[1].text,
          'TR<$prefix3996🌍>${ideographic1333}TR<\u3000语🚀>',
        );
        expect(
          result.segments.every((s) => !_hasUnpairedSurrogate(s.text)),
          isTrue,
        );
      },
    );

    test(
      'keeps total byte/character limits and skips all-blank long segments',
      () async {
        var calls = 0;
        final provider = _gemini((version, entries) {
          calls++;
          return _reply(version, entries, _translateEntry);
        });

        final longBlank = ' ' * 8000;
        final blankResult = await provider.translate(
          TranslationRequest(
            recordId: 'record-blank-only',
            sourceVersion: 'v8',
            targetLanguage: 'en',
            segments: [TranslationSegment(id: 'seg-blank', text: longBlank)],
          ),
        );
        expect(blankResult.segments.single.id, 'seg-blank');
        expect(blankResult.segments.single.text, longBlank);
        expect(calls, 0);

        await expectLater(
          provider.translate(
            TranslationRequest(
              recordId: 'record-over-chars',
              sourceVersion: 'v9',
              targetLanguage: 'en',
              segments: [
                TranslationSegment(id: 'seg-huge', text: 'A${' ' * 192000}'),
              ],
            ),
          ),
          _fails('invalid_request'),
        );

        await expectLater(
          provider.translate(
            TranslationRequest(
              recordId: 'record-over-total',
              sourceVersion: 'v10',
              targetLanguage: 'en',
              segments: [
                TranslationSegment(id: 'seg-a', text: ' ' * 100000),
                TranslationSegment(id: 'seg-b', text: 'A${' ' * 95000}'),
              ],
            ),
          ),
          _fails('invalid_request'),
        );
        expect(calls, 0);
      },
    );
  });
}
