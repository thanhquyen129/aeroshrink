import '../../core/generated/batch_queue_api.g.dart';

enum CompressionHistoryKind { running, awaitingTrash, trashed, other }

class CompressionHistoryEntry {
  const CompressionHistoryEntry({
    required this.jobId,
    required this.sortEpochMs,
    required this.kind,
    required this.committed,
    required this.skipped,
    required this.failed,
    required this.originalBytes,
    required this.compressedBytes,
    required this.savedBytes,
    required this.pendingTrash,
    this.jobStatus,
    this.trashStatus,
  });

  final String jobId;
  final int sortEpochMs;
  final CompressionHistoryKind kind;
  final int committed;
  final int skipped;
  final int failed;
  final int originalBytes;
  final int compressedBytes;
  final int savedBytes;
  final int pendingTrash;
  final BatchJobStatus? jobStatus;
  final SafetyNetTrashStatus? trashStatus;
}

bool safetyNetNeedsCleanup(SafetyNetTrashStatus status) {
  return status == SafetyNetTrashStatus.pending ||
      status == SafetyNetTrashStatus.partial ||
      status == SafetyNetTrashStatus.userCancelled ||
      status == SafetyNetTrashStatus.manualRequired;
}

bool isLiveBatchJob(BatchJobStatus status) {
  return status == BatchJobStatus.queued ||
      status == BatchJobStatus.running ||
      status == BatchJobStatus.paused ||
      status == BatchJobStatus.thermalPaused;
}

List<CompressionHistoryEntry> buildCompressionHistory({
  required List<BatchJobSnapshot> jobs,
  required List<SafetyNetRecord> records,
}) {
  final jobsById = <String, BatchJobSnapshot>{
    for (final job in jobs) job.jobId: job,
  };
  final recordsById = <String, SafetyNetRecord>{
    for (final record in records) record.jobId: record,
  };
  final ids = <String>{...jobsById.keys, ...recordsById.keys};
  final entries = <CompressionHistoryEntry>[];
  for (final id in ids) {
    final job = jobsById[id];
    final record = recordsById[id];
    final committed = job?.committedCount ?? record?.filesCommitted ?? 0;
    final skipped = job?.skippedNoGainCount ?? record?.filesSkippedNoGain ?? 0;
    final failed = job?.failedCount ?? record?.filesFailed ?? 0;
    final original = job?.totalOriginalBytes ?? record?.totalOriginalBytes ?? 0;
    final compressed =
        job?.totalCompressedBytes ?? record?.totalCompressedBytes ?? 0;
    final saved = job?.totalBytesSaved ?? record?.totalBytesSaved ?? 0;
    final recordGap = record == null
        ? 0
        : record.filesCommitted - record.filesTrashed;
    final recordPending = recordGap > 0 ? recordGap : 0;
    final jobPending =
        job != null && job.pendingTrashCount > 0 ? job.pendingTrashCount : 0;
    final pending = jobPending > recordPending ? jobPending : recordPending;
    final kind = _kind(job: job, record: record, pending: pending);
    final sort = job?.updatedAtEpochMs ?? record?.createdAtEpochMs ?? 0;
    entries.add(
      CompressionHistoryEntry(
        jobId: id,
        sortEpochMs: sort > (record?.createdAtEpochMs ?? 0)
            ? sort
            : (record?.createdAtEpochMs ?? sort),
        kind: kind,
        committed: committed,
        skipped: skipped,
        failed: failed,
        originalBytes: original,
        compressedBytes: compressed,
        savedBytes: saved,
        pendingTrash: pending,
        jobStatus: job?.status,
        trashStatus: record?.trashStatus,
      ),
    );
  }
  entries.sort((a, b) => b.sortEpochMs.compareTo(a.sortEpochMs));
  return entries;
}

int pendingOriginalCleanupCount({
  required List<BatchJobSnapshot> jobs,
  required List<SafetyNetRecord> records,
}) {
  var total = 0;
  for (final entry in buildCompressionHistory(jobs: jobs, records: records)) {
    if (entry.kind == CompressionHistoryKind.awaitingTrash) {
      total += entry.pendingTrash;
    }
  }
  return total;
}

CompressionHistoryKind _kind({
  required BatchJobSnapshot? job,
  required SafetyNetRecord? record,
  required int pending,
}) {
  final status = job?.status;
  if (status != null && isLiveBatchJob(status)) {
    return CompressionHistoryKind.running;
  }
  if (status == BatchJobStatus.awaitingTrash ||
      (record != null &&
          safetyNetNeedsCleanup(record.trashStatus) &&
          pending > 0)) {
    return CompressionHistoryKind.awaitingTrash;
  }
  if (job?.trashCompleted == true ||
      record?.trashStatus == SafetyNetTrashStatus.trashed) {
    return CompressionHistoryKind.trashed;
  }
  return CompressionHistoryKind.other;
}
