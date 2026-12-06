import 'package:flutter/material.dart';

import '../../core/generated/batch_queue_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/format_bytes.dart';

class SafetyNetHistorySheet extends StatelessWidget {
  const SafetyNetHistorySheet({required this.repository, super.key});

  final BatchQueueRepository repository;

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final records = repository.safetyNetHistory;
    final now = DateTime.now().millisecondsSinceEpoch;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scrollController) {
        return Material(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  s.safetyNetTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              Expanded(
                child: records.isEmpty
                    ? const Center(child: Text('—'))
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
                            ),
                            subtitle: Text(
                              s.safetyRowSubtitle(
                                _statusLabel(s, r.trashStatus),
                                '$daysLeft',
                              ),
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
                                          title: Text(m.displayName),
                                          subtitle: Text(
                                            '${formatBytes(m.originalSizeBytes)} → ${formatBytes(m.compressedSizeBytes)}',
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
