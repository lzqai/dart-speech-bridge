import 'package:speech_bridge/speech_bridge.dart';

/// Discard the response if the user edited the source while it was in flight.
/// For persistent stores, compare versions again in the write transaction.
Future<TranslationResult?> translateCurrent({
  required TranslationProvider provider,
  required TranslationRequest request,
  required String Function() currentVersion,
}) async {
  if (request.sourceVersion != currentVersion()) return null;
  final result = await provider.translate(request);
  return request.sourceVersion == currentVersion() ? result : null;
}
