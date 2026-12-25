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

const _meetingTranslations = {
  '我们什么时候发布？': 'When do we launch?',
  '周五下午。': 'Friday afternoon.',
};

http.Response _json(Object data, {int statusCode = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  statusCode,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _badRequest(String message) => _json({
  'error': {'message': message},
}, statusCode: 400);

http.Response _meetingTranslate(http.Request request) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(request.bodyBytes));
  } on FormatException {
    return _badRequest('Invalid JSON translation request.');
  }
  if (decoded is! List<Object?> || decoded.isEmpty) {
    return _badRequest('Expected a non-empty translation request list.');
  }
  final replies = <Map<String, Object?>>[];
  for (final item in decoded) {
    if (item is! Map<String, Object?> || item.length != 1) {
      return _badRequest('Expected objects with only a Text field.');
    }
    final text = item['Text'];
    if (text is! String) {
      return _badRequest('Expected a string Text field.');
    }
    final translated = _meetingTranslations[text];
    if (translated == null) {
      return _badRequest('Unsupported demo translation text.');
    }
    replies.add({
      'translations': [
        {'text': translated, 'to': 'en'},
      ],
    });
  }
  return _json(replies);
}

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
    ('POST', '/translate') => _meetingTranslate(request),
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
