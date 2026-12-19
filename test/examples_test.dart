import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

import '../example/src/fixtures.dart';
import '../example/transcription.dart';
import '../example/translation.dart';

void main() {
  test(
    'inline results skip the job store and stale translations are discarded',
    () async {
      final client = meetingClient();
      addTearDown(client.close);
      final speech = DeepgramTranscriptionProvider(
        apiKey: demoKey,
        client: client,
      );
      final translator = AzureTranslationProvider(
        apiKey: demoKey,
        region: () async => 'global',
        client: client,
      );
      addTearDown(speech.close);
      addTearDown(translator.close);
      final audio = demoAudio();
      final update = await transcribeOnce(
        provider: speech,
        audio: audio,
        onQueued: (_) async => fail('Inline jobs have no remote handle.'),
      );
      final request = TranslationRequest(
        recordId: audio.recordId,
        sourceVersion: 'v1',
        targetLanguage: 'en',
        segments: [
          for (final s in update.result!.segments)
            TranslationSegment(id: s.id, text: s.text),
        ],
      );
      var revision = 'v1';
      final pending = translateCurrent(
        provider: translator,
        request: request,
        currentVersion: () => revision,
      );
      revision = 'v2';
      expect(await pending, isNull);
    },
  );

  test('a stale source skips translation before sending', () async {
    final translator = AzureTranslationProvider(
      apiKey: () async => fail('No credentials should be read.'),
      region: () async => 'global',
      client: meetingClient()..close(),
    );
    addTearDown(translator.close);
    final result = await translateCurrent(
      provider: translator,
      request: const TranslationRequest(
        recordId: 'demo',
        sourceVersion: 'old',
        targetLanguage: 'en',
        segments: [TranslationSegment(id: 'a', text: 'demo')],
      ),
      currentVersion: () => 'new',
    );
    expect(result, isNull);
  });
}
