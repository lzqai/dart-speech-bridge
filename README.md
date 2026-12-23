# Dart Speech Bridge

[简体中文](README.zh-CN.md) · [Project on lzqai.com](https://lzqai.com/en/projects/dart-speech-bridge/) · [Examples](example/) · [Security](SECURITY.md) · [Logo](assets/logo.png) · [Joe Lee (李洲权) · LZQ AI](https://lzqai.com/)

**Build bilingual transcripts that keep each translation with the right speaker and timestamp.**

Dart Speech Bridge is a pure Dart SDK by Joe Lee for meeting notes, subtitles and voice journals. Transcribe a recording with Deepgram or AssemblyAI, then translate the segments with Azure Translator or Gemini. Match translations by segment ID so a blank line doesn't shift the rest of the conversation.

[Try a two-speaker meeting](example/quick_start.dart) or [resume a saved transcription job](example/resume_job.dart). Both demos run offline with simulated responses. Real transcription and translation use the providers you configure.

![Dart Speech Bridge banner](assets/banner.png)

**[v0.1.0](https://github.com/lzqai/dart-speech-bridge/releases/tag/v0.1.0)** · [MIT](LICENSE) · Dart ^3.13.0 · One runtime dependency (`http`) · No Flutter dependency

![Offline demo showing two speakers with Chinese and English text, then a saved AssemblyAI job resuming without another upload.](assets/demo.gif)

*13-second visualization of the two command-line examples below. All responses are simulated.*

## Try a bilingual meeting

From the package root, install dependencies and run the example. Both demos use synthetic input and mock HTTP responses. No service account, microphone or audio file is needed.

```sh
dart pub get
dart run example/quick_start.dart
```

```text
[0s] Speaker 1
我们什么时候发布？
When do we launch?

[3s] Speaker 2
周五下午。
Friday afternoon.
```

[Quick start](example/quick_start.dart) matches each translation to the original segment ID. Timing and speaker labels stay with the transcript. Blank lines retain their positions.

Insert a blank cue at 2 seconds and a translation can slip into the wrong line. [See how to keep “Friday afternoon” at 3 seconds in a bilingual transcript](https://lzqai.com/en/blog/align-bilingual-subtitles-dart/).

## Pick a provider

| Adapter | Operation | What the caller handles |
| --- | --- | --- |
| Deepgram | Inline transcription | Keep the returned result. A later read uses the same handle locally. |
| AssemblyAI | Queued transcription | Save the provider and job ID. Each read checks status once. |
| Azure Translator | Batch translation | Supply the region and a key. Select one target language per request. |
| Gemini | Structured translation | Supply a model and key. Temporary aliases keep local IDs out of the request. |

## Resume without another upload

Use a fresh filename. The first command saves a simulated job and exits. The second process only accepts status checks. Reusing an existing filename for `start` fails safely.

```sh
dart run example/resume_job.dart start demo.job.json
dart run example/resume_job.dart resume demo.job.json
```

```text
Offline start | Saved assemblyai/demo-job
Poll 1 | running
Poll 2 | succeeded
Offline resume | Friday afternoon.
```

For real jobs, use credentials for the same project. [Resume example](example/resume_job.dart) demonstrates the state transitions. In production, use bounded polling with backoff. If `submissionUnknown` is true, check the provider before resubmitting.

## Install from GitHub

Add the tagged version to your application's `pubspec.yaml`, then run `dart pub get`.

```yaml
dependencies:
  speech_bridge:
    git:
      url: https://github.com/lzqai/dart-speech-bridge.git
      ref: v0.1.0
```

The following function sends audio to Deepgram when called with a real key. Obtain consent first. Real services may charge for processing.

```dart
import 'package:speech_bridge/speech_bridge.dart';

Future<TranscriptionUpdate> transcribe(
  AudioInput audio,
  Future<String> Function() readKey,
) async {
  final speech = DeepgramTranscriptionProvider(apiKey: readKey);
  try {
    final job = await speech.start(
      audio,
      const TranscriptionOptions(language: 'zh'),
    );
    return await speech.read(job);
  } finally {
    speech.close();
  }
}
```

For a queued provider, [save the handle before polling](example/transcription.dart). The provider instance selects the service. The SDK does not persist jobs, record audio or manage a queue. The caller closes any injected HTTP client.

Before writing a translation, [compare the source version](example/translation.dart) with the current document. A changed source can make an otherwise valid response stale.

## Verification and scope

Run `dart analyze --fatal-infos` and `dart test`. The fixtures verify adapter behavior offline. Live endpoints, browser restrictions, audio quality and provider pricing are outside this test suite. Language and model support varies by adapter.

[Contributing](CONTRIBUTING.md) · [Changes](CHANGELOG.md) · [Privacy and credentials](SECURITY.md)

## License

[MIT](LICENSE) · Copyright © 2026 Joe Lee (LZQ AI)
