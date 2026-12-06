import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/features/safety_net/compression_history.dart';
import 'package:aeroshrink/features/safety_net/reclaim_originals.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reclaim list keeps only originals whose compressed copy is still valid', () {
    final kept = _mapping('keep', 'content://orig/1', 'content://out/1');
    final originalGone = _mapping('gone', 'content://orig/2', 'content://out/2');
    final compressedGone =
        _mapping('lost-copy', 'content://orig/3', 'content://out/3');
    final live = _mapping('live', 'content://orig/4', 'content://out/4');
    final alreadyTrashed = _mapping(
      'trashed',
      'content://orig/5',
      'content://out/5',
      trashedAt: 9,
    );

    final rows = selectReclaimableOriginals(
      mappings: [kept, originalGone, compressedGone, live, alreadyTrashed],
      probes: [
        _probe('content://orig/1', true, 2000),
        _probe('content://out/1', true, 800),
        _probe('content://out/2', true, 800),
        _probe('content://orig/3', true, 2000),
        _probe('content://out/3', false, 0),
        _probe('content://orig/4', true, 2000),
        _probe('content://out/4', true, 800),
        _probe('content://orig/5', true, 2000),
        _probe('content://out/5', true, 800),
      ],
      activeSourceUris: {'content://orig/4'},
    );

    expect(rows.map((row) => row.mappingId), ['keep']);
  });

  test('volume alias and phasset prefix still match a live probe', () {
    final row = _mapping(
      'alias',
      'content://media/external_primary/images/media/7',
      'phasset://COMPRESSED-ID',
    );
    final rows = selectReclaimableOriginals(
      mappings: [row],
      probes: [
        _probe('content://media/external/images/media/7', true, 50),
        _probe('COMPRESSED-ID', true, 20),
      ],
      activeSourceUris: const {},
    );
    expect(rows, hasLength(1));
  });

  test('awaiting-trash history survives when the in-memory batch is gone', () {
    final entries = buildCompressionHistory(
      jobs: [
        _job('job-wait', BatchJobStatus.awaitingTrash, pending: 3),
        _job('job-run', BatchJobStatus.running, pending: 0),
      ],
      records: [
        _record('job-wait', SafetyNetTrashStatus.pending, trashed: 0),
        _record('job-done', SafetyNetTrashStatus.trashed, trashed: 2),
      ],
    );
    expect(entries.first.jobId, 'job-run');
    expect(
      entries.firstWhere((entry) => entry.jobId == 'job-wait').kind,
      CompressionHistoryKind.awaitingTrash,
    );
    expect(
      entries.firstWhere((entry) => entry.jobId == 'job-done').kind,
      CompressionHistoryKind.trashed,
    );
    expect(
      pendingOriginalCleanupCount(
        jobs: [
          _job('job-wait', BatchJobStatus.awaitingTrash, pending: 3),
        ],
        records: [
          _record('job-wait', SafetyNetTrashStatus.pending, trashed: 0),
        ],
      ),
      3,
    );
  });
}

SafetyNetItemMapping _mapping(
  String id,
  String original,
  String compressed, {
  int? trashedAt,
}) {
  return SafetyNetItemMapping(
    mappingId: id,
    jobId: 'job',
    itemId: id,
    originalUri: original,
    compressedUri: compressed,
    displayName: id,
    originalSizeBytes: 2000,
    compressedSizeBytes: 800,
    committedAtEpochMs: 10,
    trashedAtEpochMs: trashedAt,
  );
}

GalleryUriProbe _probe(String uri, bool exists, int size) {
  return GalleryUriProbe(uri: uri, exists: exists, sizeBytes: size);
}

BatchJobSnapshot _job(String id, BatchJobStatus status, {required int pending}) {
  return BatchJobSnapshot(
    jobId: id,
    trigger: BatchJobTrigger.manual,
    status: status,
    createdAtEpochMs: 100,
    updatedAtEpochMs: status == BatchJobStatus.running ? 300 : 200,
    totalCount: 3,
    queuedCount: status == BatchJobStatus.running ? 1 : 0,
    runningCount: status == BatchJobStatus.running ? 1 : 0,
    committedCount: 2,
    skippedNoGainCount: 0,
    failedCount: 0,
    cancelledCount: 0,
    totalOriginalBytes: 3000,
    totalCompressedBytes: 1000,
    totalBytesSaved: 2000,
    overallProgress: 1,
    currentThermalState: BatchThermalState.nominal,
    thermalCooldownSecondsRemaining: 0,
    pendingTrashCount: pending,
    trashCompleted: status == BatchJobStatus.completed,
  );
}

SafetyNetRecord _record(
  String jobId,
  SafetyNetTrashStatus status, {
  required int trashed,
}) {
  return SafetyNetRecord(
    recordId: 'rec-$jobId',
    jobId: jobId,
    trigger: BatchJobTrigger.manual,
    createdAtEpochMs: 150,
    trashExpiresAtEpochMs: 0,
    filesCommitted: 2,
    filesTrashed: trashed,
    filesSkippedNoGain: 0,
    filesFailed: 0,
    totalOriginalBytes: 3000,
    totalCompressedBytes: 1000,
    totalBytesSaved: 2000,
    trashStatus: status,
  );
}
