import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

class _Client extends http.BaseClient {
  new(this.status, this.body);
  final int status;
  final Stream<List<int>> body;
  final paths = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    paths.add(request.url.path);
    if (request.url.path == '/v2/upload') {
      return http.StreamedResponse(
        Stream.value(
          utf8.encode('{"upload_url":"https://example.test/audio"}'),
        ),
        200,
      );
    }
    return http.StreamedResponse(body, status);
  }
}

void main() {
  for (final (status, code, retry, unknown) in [
    (401, 'auth', false, false),
    (403, 'auth', false, false),
    (429, 'rate_limited', true, false),
    (408, 'service', false, true),
    (503, 'service', false, true),
  ]) {
    test(
      'submit preserves $status without waiting for the body or cleanup',
      () async {
        final gate = Completer<void>();
        var cancelled = false;
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
            return gate.future;
          },
        );
        addTearDown(() {
          gate.complete();
          return body.close();
        });
        if (status != 429) body.addError(StateError('synthetic'));
        final client = _Client(status, body.stream);
        addTearDown(client.close);
        final provider = AssemblyAiTranscriptionProvider(
          apiKey: () async => 'fixture',
          client: client,
          timeout: const Duration(seconds: 1),
        );
        addTearDown(provider.close);
        await expectLater(
          provider.start(
            AudioInput(
              recordId: 'fixture',
              fileName: 'fixture.wav',
              mimeType: 'audio/wav',
              bytes: Uint8List.fromList([1]),
            ),
            const TranscriptionOptions(),
          ),
          throwsA(
            isA<ProviderFailure>()
                .having((e) => e.code, 'code', code)
                .having((e) => e.retryable, 'retryable', retry)
                .having(
                  (e) => e.submissionUnknown,
                  'submissionUnknown',
                  unknown,
                ),
          ),
        );
        expect(client.paths, ['/v2/upload', '/v2/transcript']);
        expect(cancelled, isTrue);
      },
    );
  }
}
