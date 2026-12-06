import 'package:flutter/material.dart';

import '../../core/generated/batch_queue_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/format_bytes.dart';

class SafetyNetHistorySheet extends StatelessWidget {
  const SafetyNetHistorySheet({required this.repository, super.key});

  final BatchQueueRepository repository;

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final records = repository.safetyNetHistory;
    final now = DateTime.now().millisecondsSinceEpoch;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scrollController) {
        return Material(
          color: palette.sheetSurface,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  s.safetyNetTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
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
                child: records.isEmpty
                    ? Center(
                        child: Text(
                          '—',
                          style: TextStyle(color: palette.textSecondary),
                        ),
                      )
                    : ListView.builder(
                        controller: scrollController,
                        itemCount: records.length,
                        itemBuilder: (context, index) {
                          final r = records[index];
                          final daysLeft = ((r.trashExpiresAtEpochMs - now) /
                                  (24 * 60 * 60 * 1000))
                              .ceil()
                              .clamp(0, 30);
                          return ListTile(
                            title: Text(
                              s.safetyRowTitle(
                                formatBytes(r.totalBytesSaved),
                                '${r.filesCommitted}',
                              ),
                              style: aeroFigures(
                                color: palette.textPrimary,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              s.safetyRowSubtitle(
                                _statusLabel(s, r.trashStatus),
                                '$daysLeft',
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () async {
                              await repository.loadSafetyNetMappings(r.jobId);
                              if (!context.mounted) return;
                              final mappings =
                                  repository.safetyNetMappingsForJob(r.jobId);
                              await showDialog<void>(
                                context: context,
                                builder: (_) => AlertDialog(
                                  title: Text(r.jobId),
                                  content: SizedBox(
                                    width: double.maxFinite,
                                    child: ListView.builder(
                                      shrinkWrap: true,
                                      itemCount: mappings.length,
                                      itemBuilder: (context, i) {
                                        final m = mappings[i];
                                        return ListTile(
                                          dense: true,
                                          title: Text(
                                            m.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: Text(
                                            '${formatBytes(m.originalSizeBytes)} → ${formatBytes(m.compressedSizeBytes)}',
                                            style: aeroFigures(
                                              color: AeroShrinkPalette.of(
                                                context,
                                              ).textSecondary,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(context).pop(),
                                      child: Text(s.close),
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  String _statusLabel(AeroShrinkStrings strings, SafetyNetTrashStatus status) {
    return switch (status) {
      SafetyNetTrashStatus.pending => strings.safetyStatusPending,
      SafetyNetTrashStatus.trashed => strings.safetyStatusTrashed,
      SafetyNetTrashStatus.partial => strings.safetyStatusPartial,
      SafetyNetTrashStatus.userCancelled => strings.safetyStatusCancelled,
      SafetyNetTrashStatus.manualRequired => strings.safetyStatusManualRequired,
    };
  }
}
