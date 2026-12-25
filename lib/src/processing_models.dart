import 'dart:typed_data';

/// An entire pre-recorded clip in memory. Keep [bytes] unchanged during use.
/// The file name and local record identifier stay on the calling side.
class AudioInput {
  const new({
    required this.recordId,
    required this.fileName,
    required this.mimeType,
    required this.bytes,
    this.duration,
  });
  final String recordId;
  final String fileName;
  final String mimeType;
  final Uint8List bytes;
  final Duration? duration;
}

/// Formatting preference interpreted by the chosen service.
enum TranscriptionDetailLevel { concise, standard, detailed }

/// Recording language and service-specific speech settings.
///
/// Instantiate a provider explicitly. [providerId] is optional host metadata
/// and does not switch the adapter. Language support varies by adapter.
class TranscriptionOptions {
  const new({
    this.language = 'zh',
    this.diarize = true,
    this.providerId,
    this.model,
    this.detailLevel = TranscriptionDetailLevel.standard,
  });

  final String language;
  final bool diarize;
  final String? providerId;
  final String? model;
  final TranscriptionDetailLevel detailLevel;

  static String defaultModelFor(String providerId) => switch (providerId) {
    'assemblyai' => 'assemblyai-stt-3-7',
    _ => 'nova-3',
  };

  TranscriptionOptions copyWith({
    String? language,
    bool? diarize,
    String? providerId,
    String? model,
    TranscriptionDetailLevel? detailLevel,
  }) => TranscriptionOptions(
    language: language ?? this.language,
    diarize: diarize ?? this.diarize,
    providerId: providerId ?? this.providerId,
    model: model ?? this.model,
    detailLevel: detailLevel ?? this.detailLevel,
  );
}

/// A single turn with offsets measured from the beginning of the recording.
class TranscriptionSegment {
  const new({
    required this.id,
    required this.text,
    required this.start,
    this.end,
    this.speakerId,
  });
  final String id;
  final String text;
  final Duration start;
  final Duration? end;
  final String? speakerId;
}

/// Speech segments and the language reported or requested for the clip.
class TranscriptionResult {
  const new({required this.segments, this.language});
  final List<TranscriptionSegment> segments;
  final String? language;
}

/// A running job needs another status check at a later time.
enum ProviderJobStatus { running, succeeded, failed }

/// Keep [result] for inline jobs. For queued jobs persist [provider] and [id]
/// in the scope of the account that submitted the recording.
class JobHandle {
  const new({required this.id, required this.provider, this.result});
  final String id;
  final String provider;

  /// Synchronous providers return the result without another request.
  final TranscriptionResult? result;
}

/// A status snapshot. Successful reads include a transcript in [result].
class TranscriptionUpdate {
  const new({required this.status, this.result, this.errorCode});
  final ProviderJobStatus status;
  final TranscriptionResult? result;
  final String? errorCode;
}

/// A text fragment with an application-defined identifier.
class TranslationSegment {
  const new({required this.id, required this.text});
  final String id;
  final String text;
}

/// A single target language and ordered segments with distinct nonempty IDs.
/// Keep [sourceVersion] for rejecting outdated writes in the application.
class TranslationRequest {
  const new({
    required this.recordId,
    required this.sourceVersion,
    required this.targetLanguage,
    required this.segments,
    this.sourceLanguage,
  });
  final String recordId;
  final String sourceVersion;
  final String targetLanguage;
  final String? sourceLanguage;
  final List<TranslationSegment> segments;
}

/// Translated segments in the same order and with the same IDs as the input.
class TranslationResult {
  const new({required this.segments});
  final List<TranslationSegment> segments;
}

/// Safe, bounded codes only: never include HTTP bodies, URLs with keys,
/// or upstream exception text in UI/logs.
class ProviderFailure implements Exception {
  const new(
    this.code, {
    this.retryable = false,
    this.submissionUnknown = false,
  });
  final String code;

  /// A later retry may succeed. Apply the caller's retry policy and budget.
  final bool retryable;

  /// The service may already have accepted the job. Reconcile before retrying.
  final bool submissionUnknown;
  @override
  String toString() {
    const maxCodeLength = 64;
    const redactedCode = 'redacted_code';
    var isSafe = code.isNotEmpty && code.length <= maxCodeLength;
    var previousWasDot = false;
    for (var i = 0; isSafe && i < code.length; i++) {
      final unit = code.codeUnitAt(i);
      final isAlphaNum =
          (unit >= 0x30 && unit <= 0x39) ||
          (unit >= 0x41 && unit <= 0x5A) ||
          (unit >= 0x61 && unit <= 0x7A);
      final isSeparator = unit == 0x5F || unit == 0x2D || unit == 0x2E;
      if (i == 0 || i == code.length - 1) {
        isSafe = isAlphaNum;
      } else if (isAlphaNum) {
        previousWasDot = false;
      } else if (isSeparator) {
        if (unit == 0x2E && previousWasDot) {
          isSafe = false;
        }
        previousWasDot = unit == 0x2E;
      } else {
        isSafe = false;
      }
    }
    final displayCode = isSafe ? code : redactedCode;
    return 'ProviderFailure($displayCode)';
  }
}
