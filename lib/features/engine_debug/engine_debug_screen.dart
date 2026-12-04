import 'package:flutter/material.dart';

import '../../core/generated/media_engine_api.g.dart';
import '../batch_queue/batch_queue_debug_panel.dart';
import '../batch_queue/batch_queue_repository.dart';
import 'engine_debug_controller.dart';
import 'engine_debug_strings.dart';

class EngineDebugScreen extends StatefulWidget {
  const EngineDebugScreen({
    required this.controller,
    this.batchQueueRepository,
    super.key,
  });

  final EngineDebugController controller;
  final BatchQueueRepository? batchQueueRepository;

  @override
  State<EngineDebugScreen> createState() => _EngineDebugScreenState();
}

class _EngineDebugScreenState extends State<EngineDebugScreen> {
  final TextEditingController _preflightMbController =
      TextEditingController(text: '100');
  final TextEditingController _manualPathController = TextEditingController();
  final TextEditingController _targetSizeController = TextEditingController();
  final TextEditingController _maxDimensionController = TextEditingController();

  @override
  void dispose() {
    _preflightMbController.dispose();
    _manualPathController.dispose();
    _targetSizeController.dispose();
    _maxDimensionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        return Scaffold(
          appBar: AppBar(
            title: const Text(EngineDebugStrings.screenTitle),
            actions: const [
              Padding(
                padding: EdgeInsets.only(right: 12),
                child: Chip(
                  avatar: Icon(Icons.offline_bolt_outlined, size: 16),
                  label: Text(EngineDebugStrings.offlineBadge),
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: ListView(
              key: const Key('engine_debug_list'),
              padding: const EdgeInsets.all(16),
              children: [
                _ThermalCard(controller: ctrl),
                const SizedBox(height: 12),
                _PreflightCard(
                  controller: ctrl,
                  mbController: _preflightMbController,
                ),
                const SizedBox(height: 12),
                _CleanupCard(controller: ctrl),
                const SizedBox(height: 12),
                _RunnerCard(
                  controller: ctrl,
                  manualPathController: _manualPathController,
                  targetSizeController: _targetSizeController,
                  maxDimensionController: _maxDimensionController,
                ),
                if (ctrl.concurrencyProbeResult != null) ...[
                  const SizedBox(height: 12),
                  _ConcurrencyProbeCard(result: ctrl.concurrencyProbeResult!),
                ],
                if (ctrl.lastResult != null) ...[
                  const SizedBox(height: 12),
                  _ResultCard(
                    result: ctrl.lastResult!,
                    savedPercent: ctrl.savedPercent,
                    compressionRatio: ctrl.compressionRatio,
                    throughputMbPerSec: ctrl.throughputMbPerSec,
                    progressEvents: ctrl.lastProgressUpdateCount,
                    targetAccuracySummary: ctrl.targetAccuracySummary,
                  ),
                ],
                if (widget.batchQueueRepository != null) ...[
                  const SizedBox(height: 12),
                  BatchQueueDebugPanel(
                    repository: widget.batchQueueRepository!,
                    selectedMediaProvider: () => ctrl.selectedMedia,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ThermalCard extends StatelessWidget {
  const _ThermalCard({required this.controller});

  final EngineDebugController controller;

  @override
  Widget build(BuildContext context) {
    final (label, color) = _thermalVisual(context, controller.thermalLevel);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    EngineDebugStrings.thermalSectionTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: controller.isLoadingThermal
                      ? null
                      : controller.refreshThermalLevel,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text(EngineDebugStrings.refreshThermalButton),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Chip(
              avatar: Icon(Icons.thermostat, color: color, size: 18),
              label: Text(label),
            ),
            if (controller.thermalError != null) ...[
              const SizedBox(height: 8),
              Text(
                controller.thermalError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  (String, Color) _thermalVisual(
    BuildContext context,
    DeviceThermalLevel level,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return switch (level) {
      DeviceThermalLevel.nominal => (
          EngineDebugStrings.thermalNominal,
          Colors.green.shade600,
        ),
      DeviceThermalLevel.fair => (
          EngineDebugStrings.thermalFair,
          Colors.amber.shade700,
        ),
      DeviceThermalLevel.serious => (
          EngineDebugStrings.thermalSerious,
          Colors.deepOrange.shade600,
        ),
      DeviceThermalLevel.critical => (
          EngineDebugStrings.thermalCritical,
          scheme.error,
        ),
    };
  }
}

class _PreflightCard extends StatelessWidget {
  const _PreflightCard({
    required this.controller,
    required this.mbController,
  });

  final EngineDebugController controller;
  final TextEditingController mbController;

  @override
  Widget build(BuildContext context) {
    final result = controller.preflightResult;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              EngineDebugStrings.preflightSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: mbController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: EngineDebugStrings.preflightSizeMbLabel,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  onPressed: controller.isCheckingPreflight
                      ? null
                      : () =>
                          controller.checkPreflightFromMbText(mbController.text),
                  child: const Text(EngineDebugStrings.preflightCheckButton),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (result == null)
              const Text(EngineDebugStrings.preflightNotChecked)
            else ...[
              Text(
                result.hasEnoughSpace
                    ? EngineDebugStrings.preflightStatusPass
                    : EngineDebugStrings.preflightStatusFail,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: result.hasEnoughSpace
                      ? Colors.green.shade700
                      : Theme.of(context).colorScheme.error,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${EngineDebugStrings.preflightAvailableLabel}: ${_formatBytes(result.availableBytes)}',
              ),
              Text(
                '${EngineDebugStrings.preflightRequiredLabel}: ${_formatBytes(result.requiredBytes)}',
              ),
            ],
            if (controller.preflightError != null) ...[
              const SizedBox(height: 8),
              Text(
                controller.preflightError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CleanupCard extends StatelessWidget {
  const _CleanupCard({required this.controller});

  final EngineDebugController controller;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              EngineDebugStrings.cleanupSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed:
                  controller.isCleaningTemp ? null : controller.cleanupTempFiles,
              icon: const Icon(Icons.cleaning_services_outlined),
              label: const Text(EngineDebugStrings.cleanupButton),
            ),
            if (controller.lastReclaimedBytes != null) ...[
              const SizedBox(height: 8),
              Text(
                '${EngineDebugStrings.cleanupReclaimedPrefix}: ${_formatBytes(controller.lastReclaimedBytes!)}',
              ),
            ],
            if (controller.filePickerCacheCleared != null)
              Text(
                controller.filePickerCacheCleared!
                    ? EngineDebugStrings.cleanupPickerClearedYes
                    : EngineDebugStrings.cleanupPickerClearedNo,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (controller.cleanupError != null) ...[
              const SizedBox(height: 8),
              Text(
                controller.cleanupError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RunnerCard extends StatelessWidget {
  const _RunnerCard({
    required this.controller,
    required this.manualPathController,
    required this.targetSizeController,
    required this.maxDimensionController,
  });

  final EngineDebugController controller;
  final TextEditingController manualPathController;
  final TextEditingController targetSizeController;
  final TextEditingController maxDimensionController;

  @override
  Widget build(BuildContext context) {
    final media = controller.selectedMedia;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              EngineDebugStrings.runnerSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed:
                      controller.isRunning ? null : controller.pickMediaFile,
                  icon: const Icon(Icons.perm_media_outlined),
                  label: const Text(EngineDebugStrings.pickMediaButton),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('manual_path_field'),
                    controller: manualPathController,
                    decoration: const InputDecoration(
                      labelText: EngineDebugStrings.manualPathLabel,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const Key('apply_manual_path_button'),
                  onPressed: controller.isRunning
                      ? null
                      : () => controller
                          .applyManualFilePath(manualPathController.text),
                  child: const Text(EngineDebugStrings.applyPathButton),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              media == null
                  ? EngineDebugStrings.noFileSelected
                  : '${EngineDebugStrings.selectedFileLabel}: ${media.name} (${_formatBytes(media.sizeBytes)})\n${media.path}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<MediaType>(
              value: controller.mediaType,
              decoration: const InputDecoration(
                labelText: EngineDebugStrings.mediaTypeLabel,
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: MediaType.values
                  .map(
                    (e) => DropdownMenuItem(value: e, child: Text(e.name)),
                  )
                  .toList(),
              onChanged: controller.isRunning
                  ? null
                  : (val) {
                      if (val != null) controller.setMediaType(val);
                    },
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<CompressionPreset>(
              value: controller.preset,
              decoration: const InputDecoration(
                labelText: EngineDebugStrings.presetLabel,
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: CompressionPreset.values
                  .map(
                    (e) => DropdownMenuItem(value: e, child: Text(e.name)),
                  )
                  .toList(),
              onChanged: controller.isRunning
                  ? null
                  : (val) {
                      if (val != null) controller.setPreset(val);
                    },
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<OutputFormat>(
              value: controller.outputFormat,
              decoration: const InputDecoration(
                labelText: EngineDebugStrings.outputFormatLabel,
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: OutputFormat.values
                  .map(
                    (e) => DropdownMenuItem(value: e, child: Text(e.name)),
                  )
                  .toList(),
              onChanged: controller.isRunning
                  ? null
                  : (val) {
                      if (val != null) controller.setOutputFormat(val);
                    },
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('target_size_field'),
                    controller: targetSizeController,
                    keyboardType: TextInputType.number,
                    onChanged: controller.setTargetSizeBytesFromText,
                    decoration: const InputDecoration(
                      labelText: EngineDebugStrings.targetSizeBytesLabel,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: maxDimensionController,
                    keyboardType: TextInputType.number,
                    onChanged: controller.setMaxDimensionPxFromText,
                    decoration: const InputDecoration(
                      labelText: EngineDebugStrings.maxDimensionPxLabel,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ActionChip(
                  key: const Key('preset_chip_whatsapp_16mb'),
                  label: const Text(EngineDebugStrings.presetChipWhatsApp16Mb),
                  onPressed: controller.isRunning
                      ? null
                      : () => _applyQuickTarget(16 * 1024 * 1024),
                ),
                ActionChip(
                  key: const Key('preset_chip_gmail_25mb'),
                  label: const Text(EngineDebugStrings.presetChipGmail25Mb),
                  onPressed: controller.isRunning
                      ? null
                      : () => _applyQuickTarget(25 * 1024 * 1024),
                ),
                ActionChip(
                  key: const Key('preset_chip_id_100kb'),
                  label: const Text(EngineDebugStrings.presetChipId100Kb),
                  onPressed: controller.isRunning
                      ? null
                      : () => _applyQuickTarget(100 * 1024),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(EngineDebugStrings.stripPrivacyLabel),
              value: controller.stripPrivacyMetadata,
              onChanged: controller.isRunning
                  ? null
                  : controller.setStripPrivacyMetadata,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(EngineDebugStrings.muteAudioLabel),
              value: controller.muteAudio,
              onChanged:
                  controller.isRunning ? null : controller.setMuteAudio,
            ),
            if (controller.isRunning) ...[
              LinearProgressIndicator(
                key: const Key('live_progress_indicator'),
                value: controller.progress,
              ),
              const SizedBox(height: 6),
              Text(
                '${EngineDebugStrings.liveProgressPrefix}: '
                '${(controller.progress * 100).toStringAsFixed(1)}% '
                '(${controller.progressUpdateCount} ${EngineDebugStrings.liveEventsSuffix})',
                key: const Key('live_progress_label'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (controller.activeTaskId != null)
                Text(
                  '${EngineDebugStrings.liveTaskPrefix}: ${controller.activeTaskId}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    key: const Key('run_compression_button'),
                    onPressed: controller.isRunning
                        ? null
                        : controller.runCompression,
                    icon: const Icon(Icons.compress),
                    label: const Text(EngineDebugStrings.runButton),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const Key('cancel_compression_button'),
                  onPressed: controller.isRunning
                      ? controller.cancelActiveTask
                      : null,
                  child: const Text(EngineDebugStrings.cancelButton),
                ),
              ],
            ),
            if (controller.isRunning &&
                controller.mediaType == MediaType.video) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('probe_busy_button'),
                  onPressed: controller.isProbingConcurrency
                      ? null
                      : controller.probeOverlappingVideoCall,
                  icon: const Icon(Icons.lock_clock_outlined, size: 18),
                  label: const Text(EngineDebugStrings.probeBusyButton),
                ),
              ),
            ],
            if (controller.runError != null) ...[
              const SizedBox(height: 8),
              Text(
                controller.runError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _applyQuickTarget(int bytes) {
    targetSizeController.text = bytes.toString();
    controller.applyTargetSizePreset(bytes);
  }
}

class _ConcurrencyProbeCard extends StatelessWidget {
  const _ConcurrencyProbeCard({required this.result});

  final CompressionResult result;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('concurrency_probe_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              EngineDebugStrings.concurrencyProbeSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            _MetricRow(
              label: EngineDebugStrings.resultTaskId,
              value: result.taskId,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultStatus,
              value: result.status.name,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultErrorCode,
              value: result.errorCode.name,
            ),
            if (result.errorMessage != null)
              _MetricRow(
                label: EngineDebugStrings.resultErrorMessage,
                value: result.errorMessage!,
              ),
          ],
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.result,
    required this.savedPercent,
    required this.compressionRatio,
    required this.throughputMbPerSec,
    required this.progressEvents,
    required this.targetAccuracySummary,
  });

  final CompressionResult result;
  final double? savedPercent;
  final double? compressionRatio;
  final double? throughputMbPerSec;
  final int progressEvents;
  final String? targetAccuracySummary;

  @override
  Widget build(BuildContext context) {
    final savedText = savedPercent == null
        ? EngineDebugStrings.notApplicable
        : '${savedPercent!.toStringAsFixed(1)}%';
    final ratioText = compressionRatio == null
        ? EngineDebugStrings.notApplicable
        : '${compressionRatio!.toStringAsFixed(2)}x';
    final throughputText = throughputMbPerSec == null
        ? EngineDebugStrings.notApplicable
        : '${throughputMbPerSec!.toStringAsFixed(2)} MB/s';
    final durationText = _formatDurationMs(result.durationMs);
    return Card(
      key: const Key('compression_result_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              EngineDebugStrings.resultSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            _MetricRow(
              label: EngineDebugStrings.resultTaskId,
              value: result.taskId,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultStatus,
              value: result.status.name,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultErrorCode,
              value: result.errorCode.name,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultOriginalSize,
              value: _formatBytes(result.originalSizeBytes),
            ),
            _MetricRow(
              label: EngineDebugStrings.resultCompressedSize,
              value: _formatBytes(result.compressedSizeBytes),
            ),
            _MetricRow(
              label: EngineDebugStrings.resultPercentSaved,
              value: savedText,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultCompressionRatio,
              value: ratioText,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultDurationMs,
              value: durationText,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultThroughput,
              value: throughputText,
            ),
            _MetricRow(
              label: EngineDebugStrings.resultProgressEvents,
              value: '$progressEvents',
            ),
            if (targetAccuracySummary != null)
              _MetricRow(
                label: EngineDebugStrings.resultTargetAccuracy,
                value: targetAccuracySummary!,
              ),
            if (result.outputTempPath != null)
              _MetricRow(
                label: EngineDebugStrings.resultOutputPath,
                value: result.outputTempPath!,
              ),
            if (result.outputMimeType != null)
              _MetricRow(
                label: EngineDebugStrings.resultOutputMime,
                value: result.outputMimeType!,
              ),
            if (result.errorMessage != null)
              _MetricRow(
                label: EngineDebugStrings.resultErrorMessage,
                value: result.errorMessage!,
              ),
          ],
        ),
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            child: SelectableText(value),
          ),
        ],
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  final kb = bytes / 1024;
  if (kb < 1024) {
    return '${kb.toStringAsFixed(1)} KB ($bytes B)';
  }
  final mb = kb / 1024;
  if (mb < 1024) {
    return '${mb.toStringAsFixed(2)} MB ($bytes B)';
  }
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(2)} GB ($bytes B)';
}

String _formatDurationMs(int durationMs) {
  if (durationMs < 1000) {
    return '$durationMs ms';
  }
  final seconds = durationMs / 1000.0;
  return '${seconds.toStringAsFixed(2)} s ($durationMs ms)';
}
