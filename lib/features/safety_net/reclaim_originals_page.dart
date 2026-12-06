import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/generated/batch_queue_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import '../bloat_radar/format_bytes.dart';
import '../preview/quick_lightbox_page.dart';
import 'compression_history.dart';
import 'reclaim_originals.dart';

class ReclaimOriginalsPage extends StatefulWidget {
  const ReclaimOriginalsPage({
    required this.controller,
    required this.repository,
    super.key,
  });

  final BloatRadarController controller;
  final BatchQueueRepository repository;

  @override
  State<ReclaimOriginalsPage> createState() => _ReclaimOriginalsPageState();
}

class _ReclaimOriginalsPageState extends State<ReclaimOriginalsPage> {
  final Set<String> _selected = <String>{};
  List<SafetyNetItemMapping> _rows = const <SafetyNetItemMapping>[];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan() async {
    setState(() => _loading = true);
    try {
      await widget.repository.refreshJobsAndHistory();
      final mappings = <SafetyNetItemMapping>[];
      for (final record in widget.repository.safetyNetHistory) {
        mappings.addAll(
          await widget.repository.loadSafetyNetMappings(record.jobId),
        );
      }
      final active = <String>{};
      for (final job in widget.repository.jobs) {
        if (!isLiveBatchJob(job.status)) continue;
        final items = await widget.repository.refreshJobItems(job.jobId);
        for (final item in items) {
          if (item.status == BatchItemStatus.queued ||
              item.status == BatchItemStatus.running) {
            active.add(item.sourceUri);
          }
        }
      }
      final uris = <String>[];
      final seen = <String>{};
      for (final mapping in mappings) {
        if (mapping.trashedAtEpochMs != null) continue;
        if (seen.add(mapping.originalUri)) uris.add(mapping.originalUri);
        if (seen.add(mapping.compressedUri)) uris.add(mapping.compressedUri);
      }
      final probes = <GalleryUriProbe>[];
      const chunk = 40;
      for (var i = 0; i < uris.length; i += chunk) {
        final end = i + chunk > uris.length ? uris.length : i + chunk;
        probes.addAll(
          await widget.repository.probeGalleryUris(uris.sublist(i, end)),
        );
      }
      final rows = selectReclaimableOriginals(
        mappings: mappings,
        probes: probes,
        activeSourceUris: active,
      );
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _selected.removeWhere(
          (id) => !rows.any((row) => row.mappingId == id),
        );
        _loading = false;
      });
    } catch (error, stack) {
      debugPrint('AeroShrink reclaim scan failed: $error\n$stack');
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  int get _selectedBytes {
    var total = 0;
    for (final row in _rows) {
      if (_selected.contains(row.mappingId) && row.originalSizeBytes > 0) {
        total += row.originalSizeBytes;
      }
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final reclaimBytes = _rows.fold<int>(
      0,
      (sum, row) => sum + (row.originalSizeBytes > 0 ? row.originalSizeBytes : 0),
    );
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        key: const Key('reclaim-originals-page'),
        backgroundColor: palette.scaffold,
        appBar: AppBar(
          title: Text(
            s.scanOriginalsCta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _rows.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        s.scanEmpty,
                        key: const Key('reclaim-empty'),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: palette.textSecondary),
                      ),
                    ),
                  )
                : Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Text(
                          s.scanFoundSummary(
                            '${_rows.length}',
                            formatBytes(reclaimBytes),
                          ),
                          key: const Key('reclaim-summary'),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: () {
                            setState(() {
                              if (_selected.length == _rows.length) {
                                _selected.clear();
                              } else {
                                _selected
                                  ..clear()
                                  ..addAll(_rows.map((row) => row.mappingId));
                              }
                            });
                          },
                          child: Text(
                            _selected.length == _rows.length
                                ? s.selectClear
                                : s.scanSelectAll,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                          itemCount: _rows.length,
                          itemBuilder: (context, index) {
                            final row = _rows[index];
                            final assetId = widget.controller
                                .assetIdForSource(row.originalUri);
                            return CheckboxListTile(
                              key: Key('reclaim-row-${row.mappingId}'),
                              value: _selected.contains(row.mappingId),
                              onChanged: _busy
                                  ? null
                                  : (checked) {
                                      setState(() {
                                        if (checked ?? false) {
                                          _selected.add(row.mappingId);
                                        } else {
                                          _selected.remove(row.mappingId);
                                        }
                                      });
                                    },
                              title: Text(
                                row.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${formatBytes(row.originalSizeBytes)} → ${formatBytes(row.compressedSizeBytes)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              secondary: assetId == null
                                  ? null
                                  : IconButton(
                                      tooltip: s.quickPreviewTooltip,
                                      onPressed: () {
                                        Navigator.of(context).push(
                                          MaterialPageRoute<void>(
                                            builder: (_) => QuickLightboxPage(
                                              controller: widget.controller,
                                              assetId: assetId,
                                            ),
                                          ),
                                        );
                                      },
                                      icon: const Icon(Icons.zoom_in),
                                    ),
                            );
                          },
                        ),
                      ),
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                          child: SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              key: const Key('reclaim-trash'),
                              onPressed: _busy || _selected.isEmpty
                                  ? null
                                  : () => unawaited(_trash(s)),
                              child: Text(
                                s.scanTrashCta(
                                  '${_selected.length}',
                                  formatBytes(_selectedBytes),
                                ),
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

  Future<void> _trash(AeroShrinkStrings s) async {
    final chosen = _rows
        .where((row) => _selected.contains(row.mappingId))
        .toList(growable: false);
    final byJob = <String, List<String>>{};
    for (final row in chosen) {
      byJob.putIfAbsent(row.jobId, () => <String>[]).add(row.originalUri);
    }
    setState(() => _busy = true);
    var trashedAny = false;
    try {
      for (final entry in byJob.entries) {
        final result = await widget.repository.requestTrashUris(
          entry.key,
          entry.value,
        );
        if (!mounted) return;
        if (result?.status == TrashOutcomeStatus.userCancelled) break;
        if (result?.status == TrashOutcomeStatus.trashed) trashedAny = true;
      }
      if (trashedAny) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.trashedNotice)),
        );
        await widget.controller.refreshLibraryInPlace();
      }
      await _scan();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}
