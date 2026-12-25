import 'dart:async';

import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

import '../example/translation.dart';

const _request = TranslationRequest(
  recordId: 'record-1',
  sourceVersion: 'v1',
  targetLanguage: 'en',
  segments: [TranslationSegment(id: 'line-1', text: 'Bonjour')],
);

const _result = TranslationResult(
  segments: [TranslationSegment(id: 'line-1', text: 'Hello')],
);

class _FakeTranslationProvider implements TranslationProvider {
  new(this._completer);

  final Completer<TranslationResult> _completer;
  final requests = <TranslationRequest>[];

  @override
  String get id => 'fake-translator';

  @override
  Future<TranslationResult> translate(TranslationRequest request) {
    requests.add(request);
    return _completer.future;
  }

  @override
  void close() {}
}

void main() {
  group('translateCurrent', () {
    test('discards a stale ProviderFailure', () async {
      final completer = Completer<TranslationResult>();
      final provider = _FakeTranslationProvider(completer);
      var revision = 'v1';
      final pending = translateCurrent(
        provider: provider,
        request: _request,
        currentVersion: () => revision,
      );
      expect(provider.requests, [_request]);

      revision = 'v2';
      const failure = ProviderFailure('network', retryable: true);
      completer.completeError(failure);
      expect(await pending, isNull);
    });

    test('rethrows the original ProviderFailure when current', () async {
      final completer = Completer<TranslationResult>();
      final provider = _FakeTranslationProvider(completer);
      const failure = ProviderFailure('service', retryable: true);
      final pending = translateCurrent(
        provider: provider,
        request: _request,
        currentVersion: () => 'v1',
      );
      expect(provider.requests, [_request]);

      final expectation = expectLater(pending, throwsA(same(failure)));
      completer.completeError(failure);
      await expectation;
    });

    test('rethrows non-ProviderFailure errors even when stale', () async {
      for (final error in <Object>[
        StateError('synthetic-state-error'),
        const FormatException('synthetic-format-exception'),
      ]) {
        final completer = Completer<TranslationResult>();
        final provider = _FakeTranslationProvider(completer);
        var revision = 'v1';
        final pending = translateCurrent(
          provider: provider,
          request: _request,
          currentVersion: () => revision,
        );
        expect(provider.requests, [_request]);

        revision = 'v2';
        final expectation = expectLater(pending, throwsA(same(error)));
        completer.completeError(error);
        await expectation;
      }
    });

    test('returns the result when the version stays current', () async {
      final completer = Completer<TranslationResult>();
      final provider = _FakeTranslationProvider(completer);
      final pending = translateCurrent(
        provider: provider,
        request: _request,
        currentVersion: () => 'v1',
      );
      expect(provider.requests, [_request]);

      completer.complete(_result);
      expect(await pending, same(_result));
    });

    test('discards a stale result when the version changes', () async {
      final completer = Completer<TranslationResult>();
      final provider = _FakeTranslationProvider(completer);
      var revision = 'v1';
      final pending = translateCurrent(
        provider: provider,
        request: _request,
        currentVersion: () => revision,
      );
      expect(provider.requests, [_request]);

      revision = 'v2';
      completer.complete(_result);
      expect(await pending, isNull);
    });

    test('skips translation when stale before sending', () async {
      final completer = Completer<TranslationResult>();
      final provider = _FakeTranslationProvider(completer);
      final result = await translateCurrent(
        provider: provider,
        request: _request,
        currentVersion: () => 'v2',
      );
      expect(result, isNull);
      expect(provider.requests, isEmpty);
    });
  });
}
