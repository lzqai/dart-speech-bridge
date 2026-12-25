import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:speech_bridge/src/processing_models.dart';
import 'package:speech_bridge/src/processing_providers.dart';

/// Queued transcription. Save the provider and job ID to resume polling
/// with credentials for the same project. Each read performs a single GET.
class AssemblyAiTranscriptionProvider implements TranscriptionProvider {
  new({
    required this._apiKey,
    http.Client? client,
    this._timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final Future<String> Function() _apiKey;
  final http.Client _client;
  final bool _ownsClient;
  final Duration _timeout;
  bool _closed = false;

  static const _models = {'assemblyai-stt-3-7', 'universal-2'};

  @override
  String get id => 'assemblyai';

  @override
  Future<JobHandle> start(
    AudioInput input,
    TranscriptionOptions options,
  ) async {
    if (input.bytes.isEmpty || input.recordId.trim().isEmpty) {
      throw const ProviderFailure('invalid_audio');
    }
    if (options.language != 'zh' &&
        options.language != 'en' &&
        options.language != 'auto') {
      throw const ProviderFailure('unsupported_language');
    }
    final model = (options.model == null || options.model!.trim().isEmpty)
        ? 'assemblyai-stt-3-7'
        : options.model!.trim();
    if (!_models.contains(model)) {
      throw const ProviderFailure('invalid_model');
    }
    // Snapshot one credential for both requests: uploads are project scoped.
    final key = await _key();
    final upload = http.Request('POST', _uri('/v2/upload'))
      ..headers['authorization'] = key
      ..headers['content-type'] = 'application/octet-stream'
      ..bodyBytes = input.bytes;
    final uploaded = await _request(upload);
    final uploadUrl = uploaded['upload_url'];
    final parsed = uploadUrl is String ? Uri.tryParse(uploadUrl) : null;
    if (parsed == null || parsed.scheme != 'https' || parsed.host.isEmpty) {
      throw const ProviderFailure('invalid_response');
    }

    final submit = http.Request('POST', _uri('/v2/transcript'))
      ..headers['authorization'] = key
      ..headers['content-type'] = 'application/json'
      ..body = jsonEncode({
        'audio_url': uploadUrl,
        // Both zh and en are explicitly supported by this model (2026-12-02).
        'speech_models': [model],
        if (options.language == 'auto')
          'language_detection': true
        else
          'language_code': options.language,
        'speaker_labels': options.diarize,
        if (options.detailLevel == TranscriptionDetailLevel.concise) ...{
          'format_text': true,
          'punctuate': true,
        },
        if (options.detailLevel == TranscriptionDetailLevel.detailed)
          'disfluencies': true,
      });
    final submitted = await _request(submit, submitting: true);
    final jobId = submitted['id'];
    if (jobId is! String || !_validJobId(jobId)) {
      throw const ProviderFailure('invalid_response', submissionUnknown: true);
    }
    return JobHandle(id: jobId, provider: id);
  }

  @override
  Future<TranscriptionUpdate> read(JobHandle job) async {
    if (job.provider != id || !_validJobId(job.id)) {
      throw const ProviderFailure('invalid_response');
    }
    final request = http.Request('GET', _uri('/v2/transcript/${job.id}'))
      ..headers['authorization'] = await _key();
    final body = await _request(request);
    if (body['id'] != job.id) {
      throw const ProviderFailure('invalid_response');
    }
    switch (body['status']) {
      case 'queued':
      case 'processing':
        return const TranscriptionUpdate(status: ProviderJobStatus.running);
      case 'error':
        return const TranscriptionUpdate(
          status: ProviderJobStatus.failed,
          errorCode: 'service',
        );
      case 'completed':
        return TranscriptionUpdate(
          status: ProviderJobStatus.succeeded,
          result: _result(body, job.id),
        );
      default:
        throw const ProviderFailure('invalid_response');
    }
  }

  static Uri _uri(String path) => Uri.https('api.assemblyai.com', path);

  static bool _validJobId(String value) =>
      RegExp(r'^[A-Za-z0-9_-]{1,200}$').hasMatch(value);

  Future<String> _key() async {
    if (_closed) throw const ProviderFailure('unavailable');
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
    return key;
  }

  Future<Map<String, dynamic>> _request(
    http.Request request, {
    bool submitting = false,
  }) async {
    // Recheck after asynchronous key lookup/upload before any new request.
    if (_closed) throw const ProviderFailure('unavailable');
    request.followRedirects = false;
    final http.Response response;
    try {
      response = await _client
          .send(request)
          .then<http.Response>((response) {
            final status = response.statusCode;
            if (status >= 200 && status < 300) {
              return http.Response.fromStream(response);
            }
            // A failed or stalled error body must not mask a known status.
            try {
              response.stream.listen(null).cancel().ignore();
            } on Object {
              // A custom transport can also throw synchronously on listen.
            }
            return http.Response('', status);
          })
          .timeout(_timeout);
    } on TimeoutException {
      // A local timeout cannot prove that the remote job was not created.
      throw ProviderFailure(
        'timeout',
        retryable: !submitting,
        submissionUnknown: submitting,
      );
    } on Object {
      // A custom transport can throw an Error containing sensitive details.
      throw ProviderFailure(
        'network',
        retryable: !submitting,
        submissionUnknown: submitting,
      );
    }
    final status = response.statusCode;
    if (status == 401 || status == 403) throw const ProviderFailure('auth');
    if (status == 429) {
      throw const ProviderFailure('rate_limited', retryable: true);
    }
    if (status < 200 || status >= 300) {
      final ambiguous = submitting && (status >= 500 || status == 408);
      throw ProviderFailure(
        'service',
        retryable: !submitting && (status >= 500 || status == 408),
        submissionUnknown: ambiguous,
      );
    }
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // Never expose upstream bodies or transport exception text.
    }
    throw ProviderFailure('invalid_response', submissionUnknown: submitting);
  }

  TranscriptionResult _result(Map<String, dynamic> body, String jobId) {
    final utterances = body['utterances'];
    final words = body['words'];
    if ((utterances != null && utterances is! List) ||
        (words != null && words is! List)) {
      throw const ProviderFailure('invalid_response');
    }
    final entries = utterances is List && utterances.isNotEmpty
        ? utterances
        : words is List
        ? words
        : <dynamic>[];
    final language = body['language_code'];
    if (language != null && language is! String) {
      throw const ProviderFailure('invalid_response');
    }
    if (entries.isEmpty) {
      final text = body['text'];
      if (!body.containsKey('text') ||
          (text != null && (text is! String || text.trim().isNotEmpty))) {
        // The shared model requires a real start time; never manufacture zero.
        throw const ProviderFailure('invalid_response');
      }
    }
    final segments = <TranscriptionSegment>[];
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      if (entry is! Map<String, dynamic>) {
        throw const ProviderFailure('invalid_response');
      }
      final text = entry['text'];
      final start = entry['start'];
      final end = entry['end'];
      final speaker = entry['speaker'];
      if (text is! String ||
          text.trim().isEmpty ||
          start is! num ||
          !_validMilliseconds(start) ||
          end is! num ||
          !_validMilliseconds(end) ||
          end < start ||
          (speaker != null && speaker is! String)) {
        throw const ProviderFailure('invalid_response');
      }
      segments.add(
        TranscriptionSegment(
          id: '$jobId:$index',
          text: text,
          start: Duration(microseconds: (start * 1000).round()),
          end: Duration(microseconds: (end * 1000).round()),
          speakerId: speaker is String && speaker.isNotEmpty ? speaker : null,
        ),
      );
    }
    return TranscriptionResult(
      segments: List.unmodifiable(segments),
      language: language as String?,
    );
  }

  // Keep converted microseconds inside the exact integer range on Flutter Web.
  static bool _validMilliseconds(num value) =>
      value.isFinite && value >= 0 && value <= 9007199254740;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) _client.close();
  }
}
