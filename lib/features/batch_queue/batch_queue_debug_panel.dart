import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/contracts/media_engine_gateway.dart';
import '../../core/generated/batch_queue_api.g.dart';
import 'batch_queue_repository.dart';
import 'batch_queue_strings.dart';

class BatchQueueDebugPanel extends StatefulWidget {
  const BatchQueueDebugPanel({
    required this.repository,
    this.selectedMediaProvider,
    super.key,
  });

  final BatchQueueRepository repository;
  final PickedMediaInfo? Function()? selectedMediaProvider;

  @override
  State<BatchQueueDebugPanel> createState() => _BatchQueueDebugPanelState();
}

class _BatchQueueDebugPanelState extends State<BatchQueueDebugPanel> {
  final Set<String> _expandedJobItems = <String>{};
  final Set<String> _expandedSafetyNetMappings = <String>{};
  final TextEditingController _folderPathController = TextEditingController(
    text: BatchQueueStrings.defaultStressFolderPath,
  );
  bool? _overnightEnabledDraft;
  String? _localNotice;
  int _enqueueCounter = 0;

  @override
  void dispose() {
    _folderPathController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.repository,
      builder: (context, _) {
        final repo = widget.repository;
        final overnightConfig = repo.overnightConfig;
        final effectiveOvernightEnabled =
            _overnightEnabledDraft ?? (overnightConfig?.enabled ?? false);

        return Column(
          key: const Key('batch_queue_debug_panel'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _BatchHeaderCard(
              repository: repo,
              hasMediaProvider: widget.selectedMediaProvider != null,
              folderPathController: _folderPathController,
              localNotice: _localNotice,
              onRecoverAndRefresh: () {
                setState(() => _localNotice = null);
                repo.initialize();
              },
              onEnqueueSelected: _handleEnqueueSelected,
              onEnqueueFolder: _handleEnqueueFolder,
            ),
            const SizedBox(height: 12),
            _BatchJobsCard(
              repository: repo,
              expandedJobItems: _expandedJobItems,
              onToggleJobItems: _toggleJobItems,
            ),
            const SizedBox(height: 12),
            _OvernightScheduleCard(
              repository: repo,
              enabledDraft: effectiveOvernightEnabled,
              onToggleDraft: (value) {
                setState(() => _overnightEnabledDraft = value);
              },
              onSave: () async {
                final base =
                    repo.overnightConfig ?? OvernightScheduleConfig(enabled: false);
                final updated = OvernightScheduleConfig(
                  enabled: effectiveOvernightEnabled,
                  windowStartHour: base.windowStartHour,
                  windowStartMinute: base.windowStartMinute,
                  windowEndHour: base.windowEndHour,
                  windowEndMinute: base.windowEndMinute,
                  minMediaAgeMonths: base.minMediaAgeMonths,
                  preset: base.preset,
                  outputFormat: base.outputFormat,
                  maxFilesPerNight: base.maxFilesPerNight,
                  minBatteryPercent: base.minBatteryPercent,
                );
                await repo.configureOvernightShrink(updated);
                if (mounted) {
                  setState(() => _overnightEnabledDraft = null);
                }
              },
              onCancel: () async {
                await repo.cancelOvernightShrink();
                if (mounted) {
                  setState(() => _overnightEnabledDraft = null);
                }
              },
            ),
            const SizedBox(height: 12),
            _BedsideModeCard(repository: repo),
            const SizedBox(height: 12),
            _SafetyNetHistoryCard(
              repository: repo,
              expandedMappings: _expandedSafetyNetMappings,
              onToggleMappings: _toggleSafetyNetMappings,
            ),
          ],
        );
      },
    );
  }

  Future<void> _handleEnqueueSelected() async {
    final provider = widget.selectedMediaProvider;
    if (provider == null) {
      return;
    }
    final picked = provider();
    if (picked == null) {
      setState(() => _localNotice = BatchQueueStrings.noSelectedFileForBatch);
      return;
    }
    setState(() => _localNotice = null);
    _enqueueCounter += 1;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final jobId = 'batch_${nowMs}_$_enqueueCounter';
    final itemId = '${jobId}_item_1';
    final mediaType = _inferBatchMediaType(picked.path);

    await widget.repository.enqueueBatch(
      EnqueueBatchRequest(
        jobId: jobId,
        trigger: BatchJobTrigger.manual,
        preset: BatchPreset.smartBalance,
        outputFormat: BatchOutputFormat.autoOptimal,
        stripPrivacyMetadata: false,
        autoCommitToGallery: true,
        items: <BatchItemInput>[
          BatchItemInput(
            itemId: itemId,
            sourceUri: picked.path,
            displayName: picked.name,
            mediaType: mediaType,
            originalSizeBytes: picked.sizeBytes,
          ),
        ],
      ),
    );
  }

  Future<void> _handleEnqueueFolder() async {
    final folderPath = _folderPathController.text.trim();
    if (folderPath.isEmpty) {
      setState(() => _localNotice = BatchQueueStrings.folderMissingError);
      return;
    }
    final dir = Directory(folderPath);
    List<FileSystemEntity> entries;
    try {
      if (!dir.existsSync()) {
        setState(() => _localNotice = BatchQueueStrings.folderMissingError);
        return;
      }
      entries = dir.listSync(followLinks: false);
    } on FileSystemException catch (e) {
      setState(() => _localNotice = '${BatchQueueStrings.folderMissingError} (${e.message})');
      return;
    }

    final files = entries.whereType<File>().where((file) {
      final name = _basename(file.path).toLowerCase();
      if (name.startsWith('.') || name.contains('_shrunk.')) {
        return false;
      }
      return _isSupportedMediaFile(name);
    }).toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    if (files.isEmpty) {
      setState(() => _localNotice = BatchQueueStrings.folderEmptyError);
      return;
    }

    setState(() => _localNotice = null);
    _enqueueCounter += 1;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final jobId = 'stress_${nowMs}_$_enqueueCounter';
    final albumName = _basename(folderPath);
    final items = <BatchItemInput>[];
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final stat = file.statSync();
      if (stat.size <= 0) continue;
      final name = _basename(file.path);
      items.add(
        BatchItemInput(
          itemId: '${jobId}_item_${i + 1}',
          sourceUri: file.path,
          displayName: name,
          mediaType: _inferBatchMediaType(file.path),
          originalSizeBytes: stat.size,
          albumName: albumName,
          creationTimeEpochMs: stat.modified.millisecondsSinceEpoch,
        ),
      );
    }

    if (items.isEmpty) {
      setState(() => _localNotice = BatchQueueStrings.folderEmptyError);
      return;
    }

    await widget.repository.enqueueBatch(
      EnqueueBatchRequest(
        jobId: jobId,
        trigger: BatchJobTrigger.manual,
        preset: BatchPreset.smartBalance,
        outputFormat: BatchOutputFormat.autoOptimal,
        stripPrivacyMetadata: false,
        autoCommitToGallery: true,
        items: items,
      ),
    );
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final trimmed = normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
    final idx = trimmed.lastIndexOf('/');
    return idx >= 0 ? trimmed.substring(idx + 1) : trimmed;
  }

  static bool _isSupportedMediaFile(String lowerName) {
    const exts = <String>[
      '.jpg', '.jpeg', '.png', '.webp', '.heic', '.heif',
      '.mp4', '.mov', '.m4v', '.mkv', '.3gp', '.webm',
    ];
    for (final ext in exts) {
      if (lowerName.endsWith(ext)) return true;
    }
    return false;
  }

  Future<void> _toggleJobItems(String jobId) async {
    if (_expandedJobItems.contains(jobId)) {
      setState(() => _expandedJobItems.remove(jobId));
      return;
    }
    setState(() => _expandedJobItems.add(jobId));
    await widget.repository.refreshJobItems(jobId);
  }

  Future<void> _toggleSafetyNetMappings(String jobId) async {
    if (_expandedSafetyNetMappings.contains(jobId)) {
      setState(() => _expandedSafetyNetMappings.remove(jobId));
      return;
    }
    setState(() => _expandedSafetyNetMappings.add(jobId));
    await widget.repository.loadSafetyNetMappings(jobId);
  }

  static BatchMediaType _inferBatchMediaType(String path) {
    final lower = path.toLowerCase();
    const videoExts = <String>['.mp4', '.mov', '.m4v', '.mkv', '.3gp', '.webm'];
    for (final ext in videoExts) {
      if (lower.endsWith(ext)) {
        return BatchMediaType.video;
      }
    }
    return BatchMediaType.image;
  }
}

class _BatchHeaderCard extends StatelessWidget {
  const _BatchHeaderCard({
    required this.repository,
    required this.hasMediaProvider,
    required this.folderPathController,
    required this.localNotice,
    required this.onRecoverAndRefresh,
    required this.onEnqueueSelected,
    required this.onEnqueueFolder,
  });

  final BatchQueueRepository repository;
  final bool hasMediaProvider;
  final TextEditingController folderPathController;
  final String? localNotice;
  final VoidCallback onRecoverAndRefresh;
  final VoidCallback onEnqueueSelected;
  final VoidCallback onEnqueueFolder;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const Key('batch_header_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              BatchQueueStrings.sectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  avatar: const Icon(Icons.savings_outlined, size: 16),
                  label: Text(
                    '${BatchQueueStrings.totalSavedLabel}: '
                    '${_formatBatchBytes(repository.aggregateBytesSaved)}',
                  ),
                ),
                if (repository.recoveredJobs.isNotEmpty)
                  Chip(
                    avatar: const Icon(Icons.restore, size: 16),
                    label: Text(
                      '${BatchQueueStrings.recoveredJobsLabel}: '
                      '${repository.recoveredJobs.length}',
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  key: const Key('batch_recover_button'),
                  onPressed: repository.isLoading ? null : onRecoverAndRefresh,
                  icon: const Icon(Icons.sync, size: 18),
                  label: const Text(BatchQueueStrings.refreshRecoverButton),
                ),
                if (hasMediaProvider)
                  FilledButton.icon(
                    key: const Key('batch_enqueue_selected_button'),
                    onPressed: repository.isLoading ? null : onEnqueueSelected,
                    icon: const Icon(Icons.playlist_add, size: 18),
                    label: const Text(BatchQueueStrings.enqueueSelectedButton),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('batch_folder_path_field'),
                    controller: folderPathController,
                    decoration: const InputDecoration(
                      labelText: BatchQueueStrings.folderPathLabel,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: const Key('batch_enqueue_folder_button'),
                  onPressed: repository.isLoading ? null : onEnqueueFolder,
                  icon: const Icon(Icons.folder_copy_outlined, size: 18),
                  label: const Text(BatchQueueStrings.enqueueFolderButton),
                ),
              ],
            ),
            if (localNotice != null) ...[
              const SizedBox(height: 8),
              Text(
                localNotice!,
                style: TextStyle(color: scheme.error),
              ),
            ],
            if (repository.lastErrorMessage != null) ...[
              const SizedBox(height: 8),
              Container(
                key: const Key('batch_queue_error_banner'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        repository.lastErrorMessage!,
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: repository.clearError,
                      child: const Text(BatchQueueStrings.dismissErrorButton),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BatchJobsCard extends StatelessWidget {
  const _BatchJobsCard({
    required this.repository,
    required this.expandedJobItems,
    required this.onToggleJobItems,
  });

  final BatchQueueRepository repository;
  final Set<String> expandedJobItems;
  final Future<void> Function(String jobId) onToggleJobItems;

  @override
  Widget build(BuildContext context) {
    final jobs = repository.jobs;
    return Card(
      key: const Key('batch_jobs_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              BatchQueueStrings.jobsSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 10),
            if (jobs.isEmpty)
              Text(
                BatchQueueStrings.noJobsYet,
                style: Theme.of(context).textTheme.bodySmall,
              )
            else
              for (var i = 0; i < jobs.length; i++) ...[
                if (i > 0) const Divider(height: 20),
                _BatchJobTile(
                  job: jobs[i],
                  repository: repository,
                  itemsExpanded: expandedJobItems.contains(jobs[i].jobId),
                  onToggleItems: () => onToggleJobItems(jobs[i].jobId),
                ),
              ],
          ],
        ),
      ),
    );
  }
}

class _BatchJobTile extends StatelessWidget {
  const _BatchJobTile({
    required this.job,
    required this.repository,
    required this.itemsExpanded,
    required this.onToggleItems,
  });

  final BatchJobSnapshot job;
  final BatchQueueRepository repository;
  final bool itemsExpanded;
  final VoidCallback onToggleItems;

  @override
  Widget build(BuildContext context) {
    final busy = repository.isJobActionInFlight(job.jobId);
    final isTrashingThis = repository.trashingJobId == job.jobId;
    final canPause = !busy &&
        (job.status == BatchJobStatus.running ||
            job.status == BatchJobStatus.queued);
    final canResume = !busy &&
        (job.status == BatchJobStatus.paused ||
            job.status == BatchJobStatus.thermalPaused);
    final canCancel = !busy &&
        job.status != BatchJobStatus.completed &&
        job.status != BatchJobStatus.cancelled &&
        job.status != BatchJobStatus.failed;
    final showTrashButton =
        (job.pendingTrashCount > 0 && !job.trashCompleted) ||
            job.status == BatchJobStatus.awaitingTrash;

    final (thermalText, thermalColor) = _thermalBadge(
      context,
      job.currentThermalState,
      job.thermalCooldownSecondsRemaining,
    );
    final trashResult = repository.lastTrashResult?.jobId == job.jobId
        ? repository.lastTrashResult
        : null;
    final items = repository.itemsForJob(job.jobId);

    return Column(
      key: Key('batch_job_tile_${job.jobId}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              job.jobId,
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            Chip(
              visualDensity: VisualDensity.compact,
              label: Text(BatchQueueStrings.triggerLabel(job.trigger)),
            ),
            Chip(
              key: Key('batch_job_thermal_${job.jobId}'),
              visualDensity: VisualDensity.compact,
              avatar: Icon(Icons.thermostat, size: 16, color: thermalColor),
              label: Text(thermalText),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '${BatchQueueStrings.jobStatusLabel(job.status)} • '
          '${(job.overallProgress.clamp(0.0, 1.0) * 100).toStringAsFixed(0)}%',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 4),
        LinearProgressIndicator(
          key: Key('batch_job_progress_${job.jobId}'),
          value: job.overallProgress.clamp(0.0, 1.0),
        ),
        const SizedBox(height: 6),
        Text(
          'Committed: ${job.committedCount}/${job.totalCount} • '
          'Skipped: ${job.skippedNoGainCount} • '
          'Failed: ${job.failedCount} • '
          'Saved: ${_formatBatchBytes(job.totalBytesSaved)}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (job.lastErrorMessage != null) ...[
          const SizedBox(height: 4),
          Text(
            job.lastErrorMessage!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              key: Key('batch_pause_${job.jobId}'),
              onPressed: canPause ? () => repository.pauseJob(job.jobId) : null,
              child: const Text(BatchQueueStrings.pauseButton),
            ),
            OutlinedButton(
              key: Key('batch_resume_${job.jobId}'),
              onPressed:
                  canResume ? () => repository.resumeJob(job.jobId) : null,
              child: const Text(BatchQueueStrings.resumeButton),
            ),
            OutlinedButton(
              key: Key('batch_cancel_${job.jobId}'),
              onPressed:
                  canCancel ? () => repository.cancelJob(job.jobId) : null,
              child: const Text(BatchQueueStrings.cancelButton),
            ),
            TextButton(
              key: Key('batch_items_${job.jobId}'),
              onPressed: onToggleItems,
              child: const Text(BatchQueueStrings.viewItemsButton),
            ),
          ],
        ),
        if (showTrashButton) ...[
          const SizedBox(height: 8),
          FilledButton.icon(
            key: Key('batch_trash_button_${job.jobId}'),
            onPressed: repository.trashingJobId != null
                ? null
                : () => repository.requestTrashOriginals(job.jobId),
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(
              isTrashingThis
                  ? BatchQueueStrings.movingToTrashLabel
                  : '${BatchQueueStrings.moveOriginalsToTrashButton} (${job.pendingTrashCount})',
            ),
          ),
        ],
        if (trashResult != null) ...[
          const SizedBox(height: 8),
          Container(
            key: Key('batch_trash_result_${job.jobId}'),
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  BatchQueueStrings.trashOutcomeMessage(trashResult.status),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                if (trashResult.message != null &&
                    trashResult.message!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    trashResult.message!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (trashResult.trashExpiresAtEpochMs > 0) ...[
                  const SizedBox(height: 2),
                  Text(
                    '${BatchQueueStrings.safetyNetRecoverableUntilPrefix}: '
                    '${_formatEpochDate(trashResult.trashExpiresAtEpochMs)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ],
        if (itemsExpanded) ...[
          const SizedBox(height: 8),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '• ${item.displayName} — '
                '${BatchQueueStrings.itemStatusLabel(item.status)} '
                '(${(item.progress.clamp(0.0, 1.0) * 100).toStringAsFixed(0)}%)',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ],
    );
  }

  (String, Color) _thermalBadge(
    BuildContext context,
    BatchThermalState state,
    int cooldownSeconds,
  ) {
    final label = BatchQueueStrings.thermalLabel(
      state,
      cooldownSecondsRemaining: cooldownSeconds,
    );
    final color = switch (state) {
      BatchThermalState.nominal => Colors.green.shade600,
      BatchThermalState.fair => Colors.amber.shade700,
      BatchThermalState.serious => Colors.deepOrange.shade600,
      BatchThermalState.critical => Theme.of(context).colorScheme.error,
    };
    return (label, color);
  }
}

class _OvernightScheduleCard extends StatelessWidget {
  const _OvernightScheduleCard({
    required this.repository,
    required this.enabledDraft,
    required this.onToggleDraft,
    required this.onSave,
    required this.onCancel,
  });

  final BatchQueueRepository repository;
  final bool enabledDraft;
  final ValueChanged<bool> onToggleDraft;
  final VoidCallback onSave;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final config = repository.overnightConfig;
    final busy = repository.isSavingOvernightConfig;

    return Card(
      key: const Key('overnight_config_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              BatchQueueStrings.overnightSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              key: const Key('overnight_enabled_switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text(BatchQueueStrings.overnightEnableLabel),
              subtitle: const Text(BatchQueueStrings.overnightNoAutoTrashNotice),
              value: enabledDraft,
              onChanged: busy ? null : onToggleDraft,
            ),
            if (config == null)
              Text(
                BatchQueueStrings.overnightNotLoaded,
                style: Theme.of(context).textTheme.bodySmall,
              )
            else
              Text(
                '${BatchQueueStrings.overnightWindowLabel}: '
                '${_formatClock(config.windowStartHour, config.windowStartMinute)}'
                ' – '
                '${_formatClock(config.windowEndHour, config.windowEndMinute)} • '
                '${BatchQueueStrings.overnightMinAgeLabel}: ${config.minMediaAgeMonths} mo • '
                '${BatchQueueStrings.overnightMaxFilesLabel}: ${config.maxFilesPerNight} • '
                '${BatchQueueStrings.overnightMinBatteryLabel}: ${config.minBatteryPercent}%',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: const Key('overnight_save_button'),
                  onPressed: busy ? null : onSave,
                  child: const Text(BatchQueueStrings.overnightSaveButton),
                ),
                OutlinedButton(
                  key: const Key('overnight_cancel_button'),
                  onPressed: busy ? null : onCancel,
                  child: const Text(BatchQueueStrings.overnightCancelButton),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BedsideModeCard extends StatelessWidget {
  const _BedsideModeCard({required this.repository});

  final BatchQueueRepository repository;

  @override
  Widget build(BuildContext context) {
    final status = repository.bedsideModeStatus;
    final busy = repository.isUpdatingBedsideMode;
    final isActive = status?.isActive ?? false;
    final targetJobId = repository.activeJobs.isNotEmpty
        ? repository.activeJobs.first.jobId
        : (repository.jobs.isNotEmpty ? repository.jobs.first.jobId : null);

    return Card(
      key: const Key('bedside_mode_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              BatchQueueStrings.bedsideSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  avatar: Icon(
                    isActive ? Icons.bedtime : Icons.bedtime_outlined,
                    size: 16,
                  ),
                  label: Text(
                    isActive
                        ? BatchQueueStrings.bedsideActiveLabel
                        : BatchQueueStrings.bedsideInactiveLabel,
                  ),
                ),
                if (status != null) ...[
                  Chip(
                    avatar: Icon(
                      status.isCharging
                          ? Icons.battery_charging_full
                          : Icons.battery_std,
                      size: 16,
                    ),
                    label: Text(
                      '${status.isCharging ? BatchQueueStrings.bedsideChargingYes : BatchQueueStrings.bedsideChargingNo} '
                      '(${status.batteryLevelPercent}%)',
                    ),
                  ),
                  if (status.screenDimmed)
                    const Chip(
                      label: Text(BatchQueueStrings.bedsideDimmedLabel),
                    ),
                  if (status.idleTimerDisabled)
                    const Chip(
                      label: Text(BatchQueueStrings.bedsideKeepAwakeLabel),
                    ),
                ],
              ],
            ),
            if (status?.stopReason != null &&
                status!.stopReason!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '${BatchQueueStrings.bedsideStopReasonPrefix}: ${status.stopReason}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (targetJobId == null && !isActive) ...[
              const SizedBox(height: 6),
              Text(
                BatchQueueStrings.bedsideNoJobHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonal(
                  key: const Key('bedside_start_button'),
                  onPressed: (!busy && !isActive && targetJobId != null)
                      ? () => repository.startBedsideMode(targetJobId)
                      : null,
                  child: const Text(BatchQueueStrings.bedsideStartButton),
                ),
                OutlinedButton(
                  key: const Key('bedside_stop_button'),
                  onPressed: (!busy && isActive)
                      ? () => repository.stopBedsideMode('user_stopped')
                      : null,
                  child: const Text(BatchQueueStrings.bedsideStopButton),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SafetyNetHistoryCard extends StatelessWidget {
  const _SafetyNetHistoryCard({
    required this.repository,
    required this.expandedMappings,
    required this.onToggleMappings,
  });

  final BatchQueueRepository repository;
  final Set<String> expandedMappings;
  final Future<void> Function(String jobId) onToggleMappings;

  @override
  Widget build(BuildContext context) {
    final records = repository.safetyNetHistory;
    return Card(
      key: const Key('safety_net_history_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              BatchQueueStrings.safetyNetSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (records.isEmpty)
              Text(
                BatchQueueStrings.noSafetyNetHistoryYet,
                style: Theme.of(context).textTheme.bodySmall,
              )
            else
              for (var i = 0; i < records.length; i++) ...[
                if (i > 0) const Divider(height: 18),
                _SafetyNetRecordTile(
                  record: records[i],
                  mappings: repository.safetyNetMappingsForJob(records[i].jobId),
                  expanded: expandedMappings.contains(records[i].jobId),
                  onToggle: () => onToggleMappings(records[i].jobId),
                ),
              ],
          ],
        ),
      ),
    );
  }
}

class _SafetyNetRecordTile extends StatelessWidget {
  const _SafetyNetRecordTile({
    required this.record,
    required this.mappings,
    required this.expanded,
    required this.onToggle,
  });

  final SafetyNetRecord record;
  final List<SafetyNetItemMapping> mappings;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: Key('safety_net_record_${record.recordId}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              record.jobId,
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            Chip(
              visualDensity: VisualDensity.compact,
              label: Text(
                BatchQueueStrings.safetyNetTrashStatusLabel(record.trashStatus),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${BatchQueueStrings.safetyNetFilesCommittedLabel}: ${record.filesCommitted} • '
          '${BatchQueueStrings.safetyNetFilesTrashedLabel}: ${record.filesTrashed} • '
          '${BatchQueueStrings.safetyNetFilesSkippedLabel}: ${record.filesSkippedNoGain} • '
          '${BatchQueueStrings.safetyNetFilesFailedLabel}: ${record.filesFailed}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Text(
          '${BatchQueueStrings.totalSavedLabel}: ${_formatBatchBytes(record.totalBytesSaved)}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (record.trashExpiresAtEpochMs > 0)
          Text(
            '${BatchQueueStrings.safetyNetRecoverableUntilPrefix}: '
            '${_formatEpochDate(record.trashExpiresAtEpochMs)}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        TextButton(
          key: Key('safety_net_mappings_button_${record.jobId}'),
          onPressed: onToggle,
          child: Text(
            expanded
                ? BatchQueueStrings.safetyNetHideMappingsButton
                : BatchQueueStrings.safetyNetViewMappingsButton,
          ),
        ),
        if (expanded) ...[
          if (mappings.isEmpty)
            Text(
              BatchQueueStrings.safetyNetNoMappings,
              style: Theme.of(context).textTheme.bodySmall,
            )
          else
            for (final mapping in mappings)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '• ${mapping.displayName}: '
                  '${_formatBatchBytes(mapping.originalSizeBytes)} -> '
                  '${_formatBatchBytes(mapping.compressedSizeBytes)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
        ],
      ],
    );
  }
}

String _formatClock(int hour, int minute) {
  final hh = hour.toString().padLeft(2, '0');
  final mm = minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

String _formatEpochDate(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true);
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

String _formatBatchBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  final kb = bytes / 1024;
  if (kb < 1024) {
    return '${kb.toStringAsFixed(1)} KB';
  }
  final mb = kb / 1024;
  if (mb < 1024) {
    return '${mb.toStringAsFixed(2)} MB';
  }
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(2)} GB';
}
