import 'dart:io';

import 'package:speech_bridge/speech_bridge.dart';

import 'src/fixtures.dart';

Future<void> main() async {
  // Both adapters share one caller-owned, entirely offline HTTP client.
  final client = meetingClient();
  final speech = DeepgramTranscriptionProvider(apiKey: demoKey, client: client);
  final translator = AzureTranslationProvider(
    apiKey: demoKey,
    region: () async => 'global',
    client: client,
  );

  try {
    final audio = demoAudio();
    final job = await speech.start(audio, const TranscriptionOptions());
    final update = await speech.read(job); // Deepgram returns an inline result.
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

    stdout.writeln('Offline demo | Deepgram + Azure');
    if (source.length != 2 || translation.segments.length != source.length) {
      throw StateError('Expected two matching segments.');
    }
    for (final (i, line) in source.indexed) {
      final translated = translation.segments[i];
      if (translated.id != line.id) throw StateError('Segment ID mismatch.');
      stdout
        ..writeln('[${line.start.inSeconds}s] Speaker ${line.speakerId}')
        ..writeln(line.text)
        ..writeln(translated.text);
    }
  } finally {
    speech.close();
    translator.close();
    client.close();
  }
}
