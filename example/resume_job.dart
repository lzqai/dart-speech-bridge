import 'dart:convert';
import 'dart:io';

import 'package:speech_bridge/speech_bridge.dart';

import 'src/fixtures.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 || !const {'start', 'resume'}.contains(args.first)) {
    stderr.writeln(
      'Usage: dart run example/resume_job.dart <start|resume> <state-file>',
    );
    exitCode = 64;
    return;
  }
  final starting = args.first == 'start';
  final state = File(args.last);
  final client = starting ? submissionClient() : pollingClient();
  final speech = AssemblyAiTranscriptionProvider(
    apiKey: demoKey,
    client: client,
  );

  try {
    if (starting) {
      // Reserve a fresh file before submitting. Never overwrite an old job.
      await state.create(exclusive: true);
      final job = await speech.start(demoAudio(), const TranscriptionOptions());
      await state.writeAsString(
        jsonEncode({'provider': job.provider, 'id': job.id}),
        mode: FileMode.append,
        flush: true,
      );
      stdout.writeln('Offline start | Saved ${job.provider}/${job.id}');
    } else {
      final job = await _loadDemoJob(state);
      final result = await _poll(speech, job);
      stdout.writeln('Offline resume | ${result.segments.single.text}');
    }
  } on FileSystemException {
    stderr.writeln(
      starting
          ? 'Use a new file in an existing writable directory.'
          : 'Unable to read the state file. Run start first.',
    );
    exitCode = 1;
  } on FormatException {
    stderr.writeln('Expected a state file created by this demo.');
    exitCode = 1;
  } finally {
    speech.close();
    client.close();
  }
}

Future<JobHandle> _loadDemoJob(File state) async {
  if (await state.length() > 1024) throw const FormatException();
  final data = jsonDecode(await state.readAsString());
  if (data case {'provider': final String provider, 'id': final String id}
      when provider == 'assemblyai' && id == 'demo-job') {
    return JobHandle(provider: provider, id: id);
  }
  throw const FormatException();
}

Future<TranscriptionResult> _poll(
  TranscriptionProvider speech,
  JobHandle job,
) async {
  // The mock completes on poll two. For a real service, use a bounded
  // backoff between reads and keep the saved handle on timeout.
  for (var attempt = 0; attempt < 2; attempt++) {
    final update = await speech.read(job);
    stdout.writeln('Poll ${attempt + 1} | ${update.status.name}');
    switch (update.status) {
      case ProviderJobStatus.running:
        continue;
      case ProviderJobStatus.succeeded:
        return update.result!;
      case ProviderJobStatus.failed:
        throw StateError('Transcription failed (${update.errorCode}).');
    }
  }
  throw StateError('Polling limit reached.');
}
