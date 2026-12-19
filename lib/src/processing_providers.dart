import 'package:speech_bridge/src/processing_models.dart';

/// Converts a recording to timed segments, either inline or through a job.
abstract interface class TranscriptionProvider {
  /// Stable adapter identifier used when routing a saved handle.
  String get id;

  /// Submits audio once. Check [ProviderFailure.submissionUnknown] on failure.
  Future<JobHandle> start(AudioInput input, TranscriptionOptions options);

  /// Reads a cached inline result or polls a remote job once.
  /// The caller decides how long to wait between polls.
  Future<TranscriptionUpdate> read(JobHandle job);

  /// Releases owned resources. The caller closes injected clients separately.
  void close();
}

/// Converts ordered text segments to a single target language.
abstract interface class TranslationProvider {
  /// Stable adapter identifier.
  String get id;

  /// Returns a complete result with the original IDs, order and blank entries.
  /// Compare the request version to the current source before saving.
  Future<TranslationResult> translate(TranslationRequest request);

  /// Releases owned resources. The caller closes injected clients separately.
  void close();
}
