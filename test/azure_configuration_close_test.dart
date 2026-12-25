import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

const _endpointUrl = 'https://api.cognitive.microsofttranslator.com';

final Matcher _unavailable = throwsA(
  isA<ProviderFailure>()
      .having((e) => e.code, 'code', 'unavailable')
      .having((e) => e.retryable, 'retryable', isFalse),
);

TranslationRequest _request(List<String> texts) => TranslationRequest(
  recordId: 'rec-close',
  sourceVersion: 'v1',
  targetLanguage: 'en',
  segments: [
    for (var i = 0; i < texts.length; i++)
      TranslationSegment(id: 's$i', text: texts[i]),
  ],
);

class _Gate {
  final started = Completer<void>();
  final value = Completer<String>();
  Future<String> call() {
    started.complete();
    return value.future;
  }
}

({AzureTranslationProvider provider, List<String> calls}) _fixture({
  Future<String> Function()? endpoint,
  Future<String> Function()? apiKey,
}) {
  final calls = <String>[];
  final client = MockClient((_) async {
    calls.add('http');
    return http.Response('', 500);
  });
  addTearDown(client.close);
  final provider = AzureTranslationProvider(
    endpoint: () {
      calls.add('endpoint');
      return endpoint?.call() ?? Future<String>.value(_endpointUrl);
    },
    apiKey: () {
      calls.add('key');
      return apiKey?.call() ?? Future<String>.value('fixture-key');
    },
    region: () async {
      calls.add('region');
      return 'global';
    },
    client: client,
  );
  addTearDown(provider.close);
  return (provider: provider, calls: calls);
}

void main() {
  group('AzureTranslationProvider configuration close regression', () {
    test('close while awaiting endpoint skips key, region, and HTTP', () async {
      final gate = _Gate();
      final f = _fixture(endpoint: gate.call);
      final pending = f.provider.translate(_request(const ['hello']));
      await gate.started.future;
      f.provider.close();
      gate.value.complete(_endpointUrl);
      await expectLater(pending, _unavailable);
      expect(f.calls, ['endpoint']);
    });

    test('close while awaiting endpoint fails whitespace-only work', () async {
      final gate = _Gate();
      final f = _fixture(endpoint: gate.call);
      final pending = f.provider.translate(_request(const [' \t\n']));
      await gate.started.future;
      f.provider.close();
      gate.value.complete(_endpointUrl);
      await expectLater(pending, _unavailable);
      expect(f.calls, ['endpoint']);
    });

    test('close while awaiting API key skips region and HTTP', () async {
      final gate = _Gate();
      final f = _fixture(apiKey: gate.call);
      final pending = f.provider.translate(_request(const ['hello']));
      await gate.started.future;
      f.provider.close();
      gate.value.complete('fixture-key');
      await expectLater(pending, _unavailable);
      expect(f.calls, ['endpoint', 'key']);
    });

    test('preserves normal blank handling when open', () async {
      final f = _fixture();
      final result = await f.provider.translate(_request(const ['', ' \t\n']));
      expect(f.calls, ['endpoint']);
      expect(result.segments.map((s) => (s.id, s.text)), [
        ('s0', ''),
        ('s1', ' \t\n'),
      ]);
    });
  });
}
