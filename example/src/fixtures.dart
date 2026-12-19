import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:speech_bridge/speech_bridge.dart';

/// Placeholder bytes for the mock transport. No microphone or file access.
AudioInput demoAudio() => AudioInput(
  recordId: 'demo-recording',
  fileName: 'demo.wav',
  mimeType: 'audio/wav',
  bytes: Uint8List.fromList([82, 73, 70, 70]),
);

/// A dummy value accepted only by the local fixtures.
Future<String> demoKey() async => 'offline-demo';

http.Response _json(Object data) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Simulate one inline transcription and one batch translation.
MockClient meetingClient() => MockClient((request) async {
  return switch ((request.method, request.url.path)) {
    ('POST', '/v1/listen') => _json({
      'metadata': {'request_id': 'meeting'},
      'results': {
        'utterances': [
          {'start': 0, 'end': 2, 'speaker': 1, 'transcript': '我们什么时候发布？'},
          {'start': 3, 'end': 5, 'speaker': 2, 'transcript': '周五下午。'},
        ],
      },
    }),
    ('POST', '/translate') => _json([
      for (final text in ['When do we launch?', 'Friday afternoon.'])
        {
          'translations': [
            {'text': text, 'to': 'en'},
          ],
        },
    ]),
    _ => throw StateError('Unexpected meeting request.'),
  };
});

/// Accept exactly one upload followed by one submission.
MockClient submissionClient() {
  var step = 0;
  return MockClient((request) async {
    return switch ((++step, request.method, request.url.path)) {
      (1, 'POST', '/v2/upload') => _json({
        'upload_url': 'https://example.test/audio',
      }),
      (2, 'POST', '/v2/transcript') => _json({'id': 'demo-job'}),
      _ => throw StateError('Unexpected submission request.'),
    };
  });
}

/// Resume allows only status checks. Any repeated upload fails the demo.
MockClient pollingClient() {
  var reads = 0;
  return MockClient((request) async {
    if (request.method != 'GET' ||
        request.url.path != '/v2/transcript/demo-job') {
      throw StateError('Expected a status check for the saved job.');
    }
    return switch (++reads) {
      1 => _json({'id': 'demo-job', 'status': 'processing'}),
      2 => _json({
        'id': 'demo-job',
        'status': 'completed',
        'utterances': [
          {
            'start': 0,
            'end': 2000,
            'speaker': 'A',
            'text': 'Friday afternoon.',
          },
        ],
      }),
      _ => throw StateError('Unexpected extra poll.'),
    };
  });
}
