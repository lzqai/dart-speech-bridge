import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:speech_bridge/src/processing_models.dart';
import 'package:speech_bridge/src/processing_providers.dart';

/// Pre-recorded Nova-3 transcription. A successful POST carries its own result;
/// reads are local and submissions are never automatically repeated.
class DeepgramTranscriptionProvider implements TranscriptionProvider {
  new({
    required this._apiKey,
    http.Client? client,
    this._timeout = const Duration(minutes: 5),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final Future<String> Function() _apiKey;
  final http.Client _client;
  final bool _ownsClient;
  final Duration _timeout;
  bool _closed = false;

  // Supported languages and aliases for this adapter.
  static const _languages = {
    'auto',
    'zh',
    'zh-CN',
    'zh-Hans',
    'zh-TW',
    'zh-Hant',
    'zh-HK',
    'en',
    'en-US',
    'en-AU',
    'en-GB',
    'en-IN',
    'en-NZ',
  };

  static const _models = {'nova-3', 'nova-2'};

  @override
  String get id => 'deepgram';

  @override
  Future<JobHandle> start(
    AudioInput input,
    TranscriptionOptions options,
  ) async {
    _ensureOpen();
    if (input.bytes.isEmpty || input.mimeType.trim().isEmpty) {
      throw const ProviderFailure('invalid_audio');
    }
    if (!_languages.contains(options.language)) {
      throw const ProviderFailure('unsupported_language');
    }
    final model = (options.model == null || options.model!.trim().isEmpty)
        ? 'nova-3'
        : options.model!.trim();
    if (!_models.contains(model)) {
      throw const ProviderFailure('invalid_model');
    }
    final String key;
    try {
      key = (await _apiKey().timeout(_timeout)).trim();
    } on Object {
      throw const ProviderFailure('unavailable');
    }
    if (key.isEmpty) throw const ProviderFailure('missing_key');
    if (key.contains('\r') || key.contains('\n')) {
      throw const ProviderFailure('auth');
    }
    final request =
        http.Request(
            'POST',
            Uri.https('api.deepgram.com', '/v1/listen', {
              'model': model,
              if (options.language == 'auto')
                'detect_language': 'true'
              else
                'language': options.language,
              'utterances': 'true',
              if (options.diarize) 'diarize_model': 'latest',
              'smart_format': 'true',
              if (options.detailLevel == TranscriptionDetailLevel.concise)
                'paragraphs': 'true',
              if (options.detailLevel == TranscriptionDetailLevel.detailed)
                'filler_words': 'true',
            }),
          )
          ..followRedirects = false
          ..headers['authorization'] = 'Token $key'
          ..headers['content-type'] = input.mimeType
          ..bodyBytes = input.bytes;

    // Credentials may have awaited storage while the owning session closed.
    _ensureOpen();
    final http.Response response;
    try {
      response = await _send(request).timeout(_timeout);
    } on TimeoutException {
      // Timeout does not imply the server stopped processing or charging.
      throw const ProviderFailure('timeout', submissionUnknown: true);
    } on Object {
      // Transport failures can happen after an upload reached Deepgram.
      // Never expose upstream exception text, which may contain credentials.
      throw const ProviderFailure('network', submissionUnknown: true);
    }

    final status = response.statusCode;
    if (status == 401 || status == 403) {
      throw const ProviderFailure('auth');
    }
    if (status == 429) {
      throw const ProviderFailure('rate_limited', retryable: true);
    }
    if (status < 200 || status >= 300) {
      throw ProviderFailure(
        'service',
        submissionUnknown: status == 408 || status >= 500,
      );
    }
    try {
      return _decode(response.bodyBytes, options.language);
    } on Object {
      // The server may have finished even if its result cannot be recovered.
      throw const ProviderFailure('invalid_response', submissionUnknown: true);
    }
  }

  Future<http.Response> _send(http.Request request) async {
    final response = await _client.send(request);
    return await http.Response.fromStream(response);
  }

  @override
  Future<TranscriptionUpdate> read(JobHandle job) async {
    if (job.provider != id || job.id.isEmpty || job.result == null) {
      throw const ProviderFailure('invalid_response');
    }
    return TranscriptionUpdate(
      status: ProviderJobStatus.succeeded,
      result: job.result,
    );
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) _client.close();
  }

  void _ensureOpen() {
    if (_closed) throw const ProviderFailure('unavailable');
  }

  JobHandle _decode(List<int> bytes, String requestedLanguage) {
    final root = _object(jsonDecode(utf8.decode(bytes)));
    final metadata = _object(root['metadata']);
    final jobId = _text(metadata['request_id']);
    final results = _object(root['results']);
    final segments = <TranscriptionSegment>[];

    void append(Map<String, dynamic> item, String text, {Object? speaker}) {
      final startSeconds = _seconds(item['start']);
      final endSeconds = _seconds(item['end']);
      if (endSeconds < startSeconds) throw const FormatException();
      segments.add(
        TranscriptionSegment(
          id: 'deepgram:$jobId:${segments.length}',
          text: text,
          start: _duration(startSeconds),
          end: _duration(endSeconds),
          speakerId: _speaker(item['speaker'] ?? speaker),
        ),
      );
    }

    final utterances = _optionalList(results['utterances']);
    if (utterances.isNotEmpty) {
      for (final entry in utterances) {
        final item = _object(entry);
        append(item, _text(item['transcript']));
      }
    } else {
      final channels = _list(results['channels']);
      if (channels.isEmpty) throw const FormatException();
      for (final entry in channels) {
        final channel = _object(entry);
        final alternatives = _list(channel['alternatives']);
        if (alternatives.isEmpty) throw const FormatException();
        final alternative = _object(alternatives.first);
        final transcript = alternative['transcript'];
        if (transcript is! String) throw const FormatException();
        final words = _optionalList(alternative['words']);
        if (words.isNotEmpty) {
          for (final entry in words) {
            final word = _object(entry);
            append(word, _wordText(word));
          }
          continue;
        }
        final before = segments.length;
        final paragraphData = alternative['paragraphs'];
        if (paragraphData != null) {
          final paragraphs = _list(_object(paragraphData)['paragraphs']);
          for (final entry in paragraphs) {
            final paragraph = _object(entry);
            for (final entry in _list(paragraph['sentences'])) {
              final sentence = _object(entry);
              append(
                sentence,
                _text(sentence['text']),
                speaker: paragraph['speaker'],
              );
            }
          }
        }
        // Untimed text must not be converted into a fictional zero-second cue.
        if (transcript.trim().isNotEmpty && segments.length == before) {
          throw const FormatException();
        }
      }
    }
    return JobHandle(
      id: jobId,
      provider: id,
      result: TranscriptionResult(
        segments: List.unmodifiable(segments),
        // The requested language can be "auto".
        language: requestedLanguage,
      ),
    );
  }

  static Map<String, dynamic> _object(Object? value) {
    if (value is! Map<String, dynamic>) throw const FormatException();
    return value;
  }

  static List<dynamic> _list(Object? value) {
    if (value is! List<dynamic>) throw const FormatException();
    return value;
  }

  static List<dynamic> _optionalList(Object? value) =>
      value == null ? const [] : _list(value);

  static String _text(Object? value) {
    if (value is! String || value.trim().isEmpty) {
      throw const FormatException();
    }
    return value.trim();
  }

  static String _wordText(Map<String, dynamic> word) {
    final punctuated = word['punctuated_word'];
    if (punctuated != null) {
      if (punctuated is! String) throw const FormatException();
      final text = punctuated.trim();
      if (text.isNotEmpty) return text;
    }
    return _text(word['word']);
  }

  static String? _speaker(Object? value) {
    if (value == null) return null;
    if (value is! int || value < 0) throw const FormatException();
    return value.toString();
  }

  static num _seconds(Object? value) {
    // Preserve microseconds across VM and Web without exceeding JS's exact
    // integer range. Check before multiplication or round() can overflow.
    const maxSafeSeconds = 9007199254;
    if (value is! num ||
        !value.isFinite ||
        value < 0 ||
        value > maxSafeSeconds) {
      throw const FormatException();
    }
    return value;
  }

  static Duration _duration(num seconds) => Duration(
    microseconds: (seconds * Duration.microsecondsPerSecond).round(),
  );
}
