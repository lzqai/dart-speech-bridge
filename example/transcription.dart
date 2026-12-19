import 'package:speech_bridge/speech_bridge.dart';

/// One submission and at most one status check. Persist queued handles in
/// [onQueued] before polling. Supply credentials when constructing [provider].
Future<TranscriptionUpdate> transcribeOnce({
  required TranscriptionProvider provider,
  required AudioInput audio,
  required Future<void> Function(JobHandle job) onQueued,
  TranscriptionOptions options = const TranscriptionOptions(),
}) async {
  final job = await provider.start(audio, options);
  if (job.result == null) await onQueued(job);
  return await provider.read(job);
}
