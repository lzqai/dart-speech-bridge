/// Transcription and translation for recorded audio.
///
/// Hosts provide credential callbacks and own any injected HTTP clients.
/// This package does not store credentials, audio, jobs or results on disk.
/// Real requests are subject to the selected service's data policies.
library;

export 'src/assemblyai_transcription_provider.dart';
export 'src/azure_translation_provider.dart';
export 'src/deepgram_transcription_provider.dart';
export 'src/gemini_translation_provider.dart';
export 'src/processing_models.dart';
export 'src/processing_providers.dart';
