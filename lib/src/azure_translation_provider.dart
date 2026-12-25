import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:speech_bridge/src/processing_models.dart';
import 'package:speech_bridge/src/processing_providers.dart';

/// Azure text translation v3.
/// No retry, fallback, or partial result publication.
class AzureTranslationProvider implements TranslationProvider {
  new({
    required this._apiKey,
    required this._region,
    this._endpoint,
    http.Client? client,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  // Official limits: 1,000 elements and 50,000 characters for one target.
  // UTF-16 units conservatively bound the count without splitting
  // surrogate pairs.
  static const _maxCharacters = 50000;
  static const _maxElements = 1000;
  // Local safety bound, not an Azure quota or subscription tier assumption.
  static const _maxBatches = 128;
  static const _timeout = Duration(seconds: 30);
  static const _globalHost = 'api.cognitive.microsofttranslator.com';
  // Match raw input before URI normalization can hide encoded authority,
  // dot segments, empty query/fragment, or noncanonical port spellings.
  static final RegExp _endpointRoot = RegExp(
    r'^https://(api\.cognitive\.microsofttranslator\.com|'
    '[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?'
    r'\.cognitiveservices\.azure\.com)(?::443)?/?$',
    caseSensitive: false,
  );
  final Future<String> Function() _apiKey;
  final Future<String> Function() _region;
  final Future<String> Function()? _endpoint;
  final http.Client _client;
  final bool _ownsClient;
  bool _closed = false;

  @override
  String get id => 'azure';

  @override
  Future<TranslationResult> translate(TranslationRequest request) async {
    if (_closed) throw const ProviderFailure('unavailable');
    // Snapshot before the first await: callers may own a mutable segment list.
    // sourceVersion remains on this request; Azure has no version/segment-ID
    // field. Compare that version in the repository before persisting results.
    final segments = List<TranslationSegment>.of(request.segments);
    if (request.recordId.trim().isEmpty ||
        request.sourceVersion.trim().isEmpty ||
        segments.isEmpty) {
      throw const ProviderFailure('invalid_request');
    }
    final target = _language(request.targetLanguage);
    final sourceValue = request.sourceLanguage?.trim();
    final source =
        sourceValue == null ||
            sourceValue.isEmpty ||
            sourceValue.toLowerCase() == 'auto'
        ? null
        : _language(sourceValue);
    final ids = <String>{};
    for (final segment in segments) {
      if (segment.id.trim().isEmpty || !ids.add(segment.id)) {
        throw const ProviderFailure('invalid_request');
      }
    }
    // Preflight every batch before credentials/network: oversized tasks cannot
    // produce an already billed prefix followed by a local size rejection.
    final plan = _plan(segments);
    final endpoint = await _translationEndpoint();
    if (_closed) throw const ProviderFailure('unavailable');
    if (plan.batches.isNotEmpty) {
      final key = await _configuration(_apiKey);
      if (_closed) throw const ProviderFailure('unavailable');
      if (key.isEmpty) throw const ProviderFailure('missing_key');
      if (key.contains('\r') || key.contains('\n')) {
        throw const ProviderFailure('auth');
      }
      final region = (await _configuration(_region)).toLowerCase();
      if (_closed) throw const ProviderFailure('unavailable');
      if (region.isNotEmpty && !RegExp(r'^[a-z0-9-]+$').hasMatch(region)) {
        throw const ProviderFailure('invalid_request');
      }
      final uri = endpoint.replace(
        queryParameters: {'api-version': '3.0', 'to': target, 'from': ?source},
      );
      for (final batch in plan.batches) {
        if (_closed) throw const ProviderFailure('unavailable');
        final response = await _send(uri, key, region, batch);
        if (_closed) throw const ProviderFailure('unavailable');
        if (response.statusCode != 200) _failStatus(response.statusCode);
        final translations = _decode(response, batch.length, target);
        for (var i = 0; i < batch.length; i++) {
          final chunk = batch[i];
          plan.parts[chunk.segmentIndex][chunk.partIndex] = translations[i];
        }
      }
    }
    return TranslationResult(
      segments: List<TranslationSegment>.unmodifiable([
        for (var i = 0; i < segments.length; i++)
          TranslationSegment(id: segments[i].id, text: plan.parts[i].join()),
      ]),
    );
  }

  Future<Uri> _translationEndpoint() async {
    final read = _endpoint;
    if (read == null) return Uri.https(_globalHost, '/translate');
    final String raw;
    try {
      raw = await Future<String>.sync(read).timeout(_timeout);
    } on Object {
      if (_closed) throw const ProviderFailure('unavailable');
      // Never expose the raw URL or callback exception, or read the key first.
      throw const ProviderFailure('invalid_endpoint');
    }
    if (_closed) throw const ProviderFailure('unavailable');
    final match = _endpointRoot.firstMatch(raw);
    // `$` may match before a final newline; require the entire raw input.
    if (match == null || match.end != raw.length) {
      throw const ProviderFailure('invalid_endpoint');
    }
    final host = match.group(1)!.toLowerCase();
    return Uri.https(
      host,
      host == _globalHost ? '/translate' : '/translator/text/v3.0/translate',
    );
  }

  static String _language(String value) {
    final language = value.trim();
    if (!RegExp(r'^[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{2,8})*$').hasMatch(language)) {
      throw const ProviderFailure('unsupported_language');
    }
    return language;
  }

  Future<String> _configuration(Future<String> Function() read) async {
    try {
      return (await Future<String>.sync(read).timeout(_timeout)).trim();
    } on TimeoutException {
      if (_closed) throw const ProviderFailure('unavailable');
      throw const ProviderFailure('timeout', retryable: true);
    } on Object {
      // Credential readers can include secret contents in their exceptions.
      throw const ProviderFailure('unavailable');
    }
  }

  static _Plan _plan(List<TranslationSegment> segments) {
    final batches = <List<_Chunk>>[];
    final parts = [for (final _ in segments) <String>[]];
    var batch = <_Chunk>[];
    var characters = 0;
    for (var index = 0; index < segments.length; index++) {
      final text = segments[index].text;
      if (text.trim().isEmpty) {
        parts[index].add(text);
        continue;
      }
      var offset = 0;
      while (offset < text.length) {
        var end = offset + _maxCharacters;
        if (end >= text.length) {
          end = text.length;
        } else if (_isHighSurrogate(text.codeUnitAt(end - 1)) &&
            _isLowSurrogate(text.codeUnitAt(end))) {
          end--;
        }
        final part = text.substring(offset, end);
        final segmentParts = parts[index];
        final partIndex = segmentParts.length;
        if (part.trim().isEmpty) {
          segmentParts.add(part);
          offset = end;
          continue;
        }
        if (batch.length == _maxElements ||
            characters + part.length > _maxCharacters) {
          batches.add(batch);
          batch = <_Chunk>[];
          characters = 0;
          if (batches.length >= _maxBatches) {
            throw const ProviderFailure('invalid_request');
          }
        }
        segmentParts.add('');
        batch.add(
          _Chunk(segmentIndex: index, partIndex: partIndex, text: part),
        );
        characters += part.length;
        offset = end;
      }
    }
    if (batch.isNotEmpty) batches.add(batch);
    return _Plan(batches: batches, parts: parts);
  }

  static bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

  Future<http.Response> _send(
    Uri uri,
    String key,
    String region,
    List<_Chunk> batch,
  ) async {
    try {
      final wire = http.Request('POST', uri)
        // Never forward a credential-bearing request to a redirect location.
        ..followRedirects = false
        ..headers.addAll({
          'Content-Type': 'application/json; charset=UTF-8',
          'Ocp-Apim-Subscription-Key': key,
          if (region.isNotEmpty && region != 'global')
            'Ocp-Apim-Subscription-Region': region,
        })
        ..body = jsonEncode([
          for (final chunk in batch) {'Text': chunk.text},
        ]);
      return await _client
          .send(wire)
          .then(http.Response.fromStream)
          .timeout(_timeout);
    } on TimeoutException {
      throw const ProviderFailure('timeout', retryable: true);
    } on Object {
      // Do not leak transport URLs, headers, upstream messages or injected
      // exceptions, including ProviderFailure from an external client.
      throw const ProviderFailure('network', retryable: true);
    }
  }

  static Never _failStatus(int status) {
    switch (status) {
      case 401:
      case 403:
        throw const ProviderFailure('auth');
      case 429:
        throw const ProviderFailure('rate_limited', retryable: true);
      case 408:
      case 504:
        throw const ProviderFailure('timeout', retryable: true);
      case 503:
        throw const ProviderFailure('unavailable', retryable: true);
      case 400:
      case 413:
        throw const ProviderFailure('invalid_request');
      default:
        throw ProviderFailure('service', retryable: status >= 500);
    }
  }

  static List<String> _decode(
    http.Response response,
    int count,
    String target,
  ) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! List || decoded.length != count) {
        throw const FormatException();
      }
      final results = <String>[];
      for (final dynamic item in decoded) {
        if (item is! Map<String, dynamic> || item.containsKey('error')) {
          throw const FormatException();
        }
        final translations = item['translations'];
        if (translations is! List || translations.length != 1) {
          throw const FormatException();
        }
        final dynamic translation = translations.single;
        if (translation is! Map<String, dynamic>) throw const FormatException();
        final text = translation['text'];
        final to = translation['to'];
        if (text is! String ||
            text.trim().isEmpty ||
            to is! String ||
            to.toLowerCase() != target.toLowerCase()) {
          throw const FormatException();
        }
        results.add(text);
      }
      return results;
    } on Object {
      throw const ProviderFailure('invalid_response');
    }
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) _client.close();
  }
}

class _Plan {
  const new({required this.batches, required this.parts});
  final List<List<_Chunk>> batches;
  final List<List<String>> parts;
}

class _Chunk {
  const new({
    required this.segmentIndex,
    required this.partIndex,
    required this.text,
  });
  final int segmentIndex;
  final int partIndex;
  final String text;
}
