import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/generated/batch_queue_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import '../bloat_radar/format_bytes.dart';
import '../shrink_flow/batch_progress_page.dart';
import 'compression_history.dart';
import 'reclaim_originals_page.dart';

class CompressionHistoryPage extends StatefulWidget {
  const CompressionHistoryPage({
    required this.controller,
    required this.repository,
    super.key,
  });

  final BloatRadarController controller;
  final BatchQueueRepository repository;

  @override
  State<CompressionHistoryPage> createState() => _CompressionHistoryPageState();
}

class _CompressionHistoryPageState extends State<CompressionHistoryPage> {
  @override
  void initState() {
    super.initState();
    widget.repository.addListener(_onChanged);
    unawaited(widget.repository.refreshJobsAndHistory());
  }

  @override
  void dispose() {
    widget.repository.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final entries = buildCompressionHistory(
      jobs: widget.repository.jobs,
      records: widget.repository.safetyNetHistory,
    );
    return PopScope(
      canPop: true,
      child: Scaffold(
        key: const Key('compression-history-page'),
        backgroundColor: palette.scaffold,
        appBar: AppBar(
          title: Text(
            s.safetyNetTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  key: const Key('scan-originals-button'),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ReclaimOriginalsPage(
                          controller: widget.controller,
                          repository: widget.repository,
                        ),
                      ),
                    );
                  },
                  child: Text(
                    s.scanOriginalsCta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
            Expanded(
              child: entries.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          s.historyEmpty,
                          key: const Key('history-empty'),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: palette.textSecondary),
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      itemCount: entries.length,
                      separatorBuilder: (context, index) =>
                          const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        return _HistoryTile(
                          entry: entry,
                          strings: s,
                          palette: palette,
                          onTap: () => unawaited(_open(entry)),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open(CompressionHistoryEntry entry) async {
    if (entry.kind == CompressionHistoryKind.running) {
      final job = _job(entry.jobId);
      if (job != null) {
        await widget.controller.adoptLiveJobIfIdle(job);
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => BatchProgressPage(
            controller: widget.controller,
            batchQueueRepository: widget.repository,
          ),
        ),
      );
      return;
    }
    await widget.repository.loadSafetyNetMappings(entry.jobId);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _HistoryJobPage(
          entry: entry,
          controller: widget.controller,
          repository: widget.repository,
        ),
      ),
    );
  }

  BatchJobSnapshot? _job(String jobId) {
    for (final job in widget.repository.jobs) {
      if (job.jobId == jobId) return job;
    }
    return null;
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    required this.entry,
    required this.strings,
    required this.palette,
    required this.onTap,
  });

  final CompressionHistoryEntry entry;
  final AeroShrinkStrings strings;
  final AeroShrinkPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final status = switch (entry.kind) {
      CompressionHistoryKind.running => strings.historyStatusRunning,
      CompressionHistoryKind.awaitingTrash => strings.historyStatusAwaiting,
      CompressionHistoryKind.trashed => strings.historyStatusTrashed,
      CompressionHistoryKind.other => strings.safetyStatusPending,
    };
    final accent = entry.kind == CompressionHistoryKind.awaitingTrash;
    return Material(
      color: palette.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: accent ? palette.emeraldAccent : palette.cardBorder,
        ),
      ),
      child: InkWell(
        key: Key('history-job-${entry.jobId}'),
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _stamp(entry.sortEpochMs),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: palette.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 4),
              Text(
                status,
                key: Key('history-status-${entry.jobId}'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: accent ? palette.emeraldAccent : palette.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${entry.committed} · ${entry.skipped} · ${entry.failed}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: aeroFigures(
                  color: palette.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                '${formatBytes(entry.originalBytes)} → ${formatBytes(entry.compressedBytes)} · ${formatBytes(entry.savedBytes)}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: aeroFigures(
                  color: palette.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HistoryJobPage extends StatefulWidget {
  const _HistoryJobPage({
    required this.entry,
    required this.controller,
    required this.repository,
  });

  final CompressionHistoryEntry entry;
  final BloatRadarController controller;
  final BatchQueueRepository repository;

  @override
  State<_HistoryJobPage> createState() => _HistoryJobPageState();
}

class _HistoryJobPageState extends State<_HistoryJobPage> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.repository.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.repository.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final mappings = widget.repository.safetyNetMappingsForJob(widget.entry.jobId);
    final awaiting = widget.entry.kind == CompressionHistoryKind.awaitingTrash ||
        _stillAwaiting();
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        backgroundColor: palette.scaffold,
        appBar: AppBar(
          title: Text(
            _stamp(widget.entry.sortEpochMs),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: Column(
          children: [
            if (widget.entry.kind == CompressionHistoryKind.trashed)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text(
                  Theme.of(context).platform == TargetPlatform.iOS
                      ? s.trashLocationIos
                      : s.trashLocationAndroid,
                  key: const Key('trash-location-hint'),
                  textAlign: TextAlign.center,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: palette.textSecondary, fontSize: 13),
                ),
              ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                itemCount: mappings.length,
                itemBuilder: (context, index) {
                  final mapping = mappings[index];
                  return ListTile(
                    title: Text(
                      mapping.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${formatBytes(mapping.originalSizeBytes)} → ${formatBytes(mapping.compressedSizeBytes)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: aeroFigures(
                        color: palette.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  );
                },
              ),
            ),
            if (awaiting)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('history-trash-job'),
                      onPressed: _busy ? null : () => unawaited(_trash(s)),
                      child: Text(
                        s.historyTrashJobCta,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  bool _stillAwaiting() {
    final record = _record();
    if (record == null) return widget.entry.kind == CompressionHistoryKind.awaitingTrash;
    final pending = record.filesCommitted - record.filesTrashed;
    return safetyNetNeedsCleanup(record.trashStatus) && pending > 0;
  }

  SafetyNetRecord? _record() {
    for (final record in widget.repository.safetyNetHistory) {
      if (record.jobId == widget.entry.jobId) return record;
    }
    return null;
  }

  Future<void> _trash(AeroShrinkStrings s) async {
    setState(() => _busy = true);
    try {
      final result =
          await widget.repository.requestTrashOriginals(widget.entry.jobId);
      if (!mounted) return;
      final status = result?.status;
      if (status == TrashOutcomeStatus.trashed) {
        final messenger = ScaffoldMessenger.of(context);
        await widget.controller.refreshLibraryInPlace();
        if (!mounted) return;
        messenger.showSnackBar(SnackBar(content: Text(s.trashedNotice)));
        Navigator.of(context).pop();
        return;
      }
      if (status == TrashOutcomeStatus.requiresManualConfirmation) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.safetyStatusManualRequired)),
        );
      } else if (status == TrashOutcomeStatus.failed ||
          status == TrashOutcomeStatus.permissionDenied ||
          result == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.errGeneric)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

String _stamp(int epochMs) {
  if (epochMs <= 0) return '—';
  final date = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '${date.year}-$month-$day $hour:$minute';
}
