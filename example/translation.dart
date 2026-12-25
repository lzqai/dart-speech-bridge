import 'package:speech_bridge/speech_bridge.dart';

/// Discard the response or [ProviderFailure] if the source changed in flight.
/// For persistent stores, compare versions again in the write transaction.
Future<TranslationResult?> translateCurrent({
  required TranslationProvider provider,
  required TranslationRequest request,
  required String Function() currentVersion,
}) async {
  if (request.sourceVersion != currentVersion()) return null;
  final TranslationResult result;
  try {
    result = await provider.translate(request);
  } on ProviderFailure {
    if (request.sourceVersion != currentVersion()) return null;
    rethrow;
  }
  return request.sourceVersion == currentVersion() ? result : null;
}
