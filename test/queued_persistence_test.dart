import 'dart:async';
import 'dart:typed_data';

import 'package:speech_bridge/speech_bridge.dart';
import 'package:test/test.dart';

import '../example/transcription.dart';

AudioInput _audio() => AudioInput(
  recordId: 'record-queued-1',
  fileName: 'synthetic.wav',
  mimeType: 'audio/wav',
  bytes: Uint8List.fromList([82, 73, 70, 70]),
);

class _FakeQueuedProvider implements TranscriptionProvider {
  new({
    required this.id,
    required this.job,
    required this.update,
    required this.events,
  });

  @override
  final String id;
  final JobHandle job;
  final TranscriptionUpdate update;
  final List<String> events;

  int startCalls = 0;
  final List<JobHandle> readJobs = [];

  @override
  Future<JobHandle> start(
    AudioInput input,
    TranscriptionOptions options,
  ) async {
    startCalls++;
    events.add('start');
    return job;
  }

  @override
  Future<TranscriptionUpdate> read(JobHandle job) async {
    events.add('read');
    readJobs.add(job);
    return update;
  }

  @override
  void close() {}
}

class _PersistenceFailure implements Exception {
  new(this.reason);

  final String reason;

  @override
  String toString() => '_PersistenceFailure($reason)';
}

void main() {
  group('transcribeOnce queued persistence', () {
    test(
      'waits for onQueued persistence before polling once without restarting',
      () async {
        final events = <String>[];
        final persistedHandles = <String, JobHandle>{};
        const expectedJob = JobHandle(
          id: 'job-queued-1',
          provider: 'fake-queued',
        );
        const expectedUpdate = TranscriptionUpdate(
          status: ProviderJobStatus.running,
        );
        final provider = _FakeQueuedProvider(
          id: expectedJob.provider,
          job: expectedJob,
          update: expectedUpdate,
          events: events,
        );
        addTearDown(provider.close);

        final audio = _audio();
        final queued = Completer<JobHandle>();
        final persistenceGate = Completer<void>();
        var finished = false;

        final pending = transcribeOnce(
          provider: provider,
          audio: audio,
          onQueued: (job) async {
            events.add('persist:start');
            queued.complete(job);
            await persistenceGate.future;
            persistedHandles[audio.recordId] = job;
            events.add('persist:done');
          },
        );
        final tracked = pending.whenComplete(() {
          finished = true;
        });

        final queuedJob = await queued.future;
        await pumpEventQueue();

        expect(finished, isFalse);
        expect(provider.startCalls, 1);
        expect(provider.readJobs, isEmpty);
        expect(persistedHandles, isEmpty);
        expect(queuedJob.provider, expectedJob.provider);
        expect(queuedJob.id, expectedJob.id);
        expect(queuedJob.result, isNull);
        expect(events, ['start', 'persist:start']);

        persistenceGate.complete();
        final update = await tracked;

        expect(finished, isTrue);
        expect(update, same(expectedUpdate));
        expect(provider.startCalls, 1);
        expect(provider.readJobs, hasLength(1));
        expect(events, ['start', 'persist:start', 'persist:done', 'read']);

        final persisted = persistedHandles[audio.recordId];
        expect(persisted, isNotNull);
        expect(persisted!.provider, expectedJob.provider);
        expect(persisted.id, expectedJob.id);
        expect(persisted.result, isNull);

        final polled = provider.readJobs.single;
        expect(polled.provider, expectedJob.provider);
        expect(polled.id, expectedJob.id);
        expect(polled.result, isNull);
      },
    );

    test(
      'rethrows the original onQueued failure and never calls read',
      () async {
        final events = <String>[];
        const expectedJob = JobHandle(
          id: 'job-queued-2',
          provider: 'fake-queued',
        );
        final provider = _FakeQueuedProvider(
          id: expectedJob.provider,
          job: expectedJob,
          update: const TranscriptionUpdate(status: ProviderJobStatus.running),
          events: events,
        );
        addTearDown(provider.close);

        final queued = Completer<JobHandle>();
        final persistenceGate = Completer<void>();
        final persistenceError = _PersistenceFailure('memory-store-write');
        var finished = false;

        final pending = transcribeOnce(
          provider: provider,
          audio: _audio(),
          onQueued: (job) async {
            events.add('persist:start');
            queued.complete(job);
            await persistenceGate.future;
          },
        );
        final tracked = pending.whenComplete(() {
          finished = true;
        });

        final queuedJob = await queued.future;
        await pumpEventQueue();

        expect(finished, isFalse);
        expect(provider.startCalls, 1);
        expect(provider.readJobs, isEmpty);
        expect(queuedJob.provider, expectedJob.provider);
        expect(queuedJob.id, expectedJob.id);
        expect(queuedJob.result, isNull);

        final failureExpectation = expectLater(
          tracked,
          throwsA(same(persistenceError)),
        );
        persistenceGate.completeError(persistenceError);
        await failureExpectation;
        await pumpEventQueue();

        expect(finished, isTrue);
        expect(provider.startCalls, 1);
        expect(provider.readJobs, isEmpty);
        expect(events, ['start', 'persist:start']);
      },
    );
  });
}
