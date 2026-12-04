import '../../core/generated/batch_queue_api.g.dart';

abstract final class BatchQueueStrings {
  static const String sectionTitle = 'Phase 2 Batch Queue & Safety Net';
  static const String jobsSectionTitle = 'Active & Recent Batch Jobs';
  static const String overnightSectionTitle = 'Overnight Smart Shrink';
  static const String bedsideSectionTitle = 'Bedside Mode (iOS Large Batches)';
  static const String safetyNetSectionTitle = '30-Day Safety Net History';

  static const String refreshRecoverButton = 'Recover & Refresh';
  static const String enqueueSelectedButton = 'Enqueue Selected File';
  static const String enqueueFolderButton = 'Enqueue Folder Batch';
  static const String folderPathLabel = 'Stress Folder Path (Gallery Album)';
  static const String defaultStressFolderPath = '/storage/emulated/0/DCIM/AeroShrinkStress';
  static const String folderMissingError = 'Folder does not exist or cannot be read.';
  static const String folderEmptyError = 'No eligible image/video files found in folder.';
  static const String pauseButton = 'Pause';
  static const String resumeButton = 'Resume';
  static const String cancelButton = 'Cancel';
  static const String viewItemsButton = 'Items';
  static const String moveOriginalsToTrashButton = 'Move Originals to Trash';
  static const String movingToTrashLabel = 'Waiting for OS Trash Confirmation...';
  static const String dismissErrorButton = 'Dismiss';

  static const String noJobsYet = 'No active or recent batch jobs.';
  static const String noSafetyNetHistoryYet =
      'No 30-day Safety Net records yet. Committed batches appear here.';
  static const String noSelectedFileForBatch =
      'Select a media file in the runner above before enqueuing a batch job.';

  static const String totalSavedLabel = 'Total Saved';
  static const String recoveredJobsLabel = 'Recovered on Startup';
  static const String pendingTrashBannerPrefix = 'Originals Ready for OS Trash';

  // Job statuses
  static const String jobStatusQueued = 'Queued';
  static const String jobStatusRunning = 'Running';
  static const String jobStatusPaused = 'Paused';
  static const String jobStatusThermalPaused = 'Paused (Thermal Guard)';
  static const String jobStatusAwaitingTrash = 'Awaiting Trash Confirmation';
  static const String jobStatusCompleted = 'Completed';
  static const String jobStatusCancelled = 'Cancelled';
  static const String jobStatusFailed = 'Failed';

  // Item statuses
  static const String itemStatusQueued = 'Queued';
  static const String itemStatusRunning = 'Compressing';
  static const String itemStatusCommitted = 'Committed to Gallery';
  static const String itemStatusSkippedNoGain = 'Skipped (< 10% Gain)';
  static const String itemStatusFailed = 'Failed';
  static const String itemStatusCancelled = 'Cancelled';

  // Triggers
  static const String triggerManual = 'Manual';
  static const String triggerOvernight = 'Overnight';
  static const String triggerBedside = 'Bedside';

  // Thermal labels
  static const String thermalNominal = 'Thermal: Nominal';
  static const String thermalFair = 'Thermal: Fair (1x Images)';
  static const String thermalSerious = 'Thermal: Serious (Cooling)';
  static const String thermalCritical = 'Thermal: Critical (Paused)';
  static const String thermalCooldownSuffix = 's cooldown';

  // Trash outcomes (Explicit Safe Trash Flow — never automatic)
  static const String trashOutcomeTrashed =
      'Originals moved to system Trash / Recently Deleted. Recoverable for 30 days.';
  static const String trashOutcomeUserCancelled =
      'Trash cancelled — all original files were kept safely untouched.';
  static const String trashOutcomeRequiresManualConfirmation =
      'Android 10 and earlier do not support a 30-day system Trash API. '
      'Originals were kept untouched so nothing is permanently deleted without your explicit confirmation.';
  static const String trashOutcomePermissionDenied =
      'Gallery permission is required to move originals to system Trash.';
  static const String trashOutcomeNothingToTrash =
      'No eligible gallery originals remain to move to Trash.';
  static const String trashOutcomeFailed =
      'Unable to move originals to Trash. All originals remain safely untouched.';

  // Safety Net 30-day labels
  static const String safetyNetStatusPending = 'Pending Trash';
  static const String safetyNetStatusTrashed = 'In 30-Day Trash';
  static const String safetyNetStatusPartial = 'Partially Trashed';
  static const String safetyNetStatusUserCancelled = 'Trash Cancelled (Originals Kept)';
  static const String safetyNetStatusManualRequired =
      'Manual Cleanup Required (Android < 11)';
  static const String safetyNetRecoverableUntilPrefix = 'Recoverable until';
  static const String safetyNetViewMappingsButton = 'Inspect Mappings';
  static const String safetyNetHideMappingsButton = 'Hide Mappings';
  static const String safetyNetNoMappings = 'No original-to-compressed mappings recorded.';
  static const String safetyNetFilesCommittedLabel = 'Committed';
  static const String safetyNetFilesTrashedLabel = 'Trashed';
  static const String safetyNetFilesSkippedLabel = 'Skipped';
  static const String safetyNetFilesFailedLabel = 'Failed';

  // Overnight Smart Shrink
  static const String overnightEnableLabel = 'Enable Overnight Smart Shrink';
  static const String overnightNoAutoTrashNotice =
      'Overnight mode pauses at Awaiting Trash and never deletes originals automatically.';
  static const String overnightWindowLabel = 'Overnight Window';
  static const String overnightMinAgeLabel = 'Min Media Age';
  static const String overnightMaxFilesLabel = 'Max Files / Night';
  static const String overnightMinBatteryLabel = 'Min Battery';
  static const String overnightSaveButton = 'Save Schedule';
  static const String overnightCancelButton = 'Cancel Schedule';
  static const String overnightNotLoaded = 'Overnight schedule not loaded yet.';

  // Bedside Mode
  static const String bedsideActiveLabel = 'Bedside Mode Active';
  static const String bedsideInactiveLabel = 'Bedside Mode Inactive';
  static const String bedsideStartButton = 'Start Bedside Mode';
  static const String bedsideStopButton = 'Stop Bedside Mode';
  static const String bedsideChargingYes = 'Charging';
  static const String bedsideChargingNo = 'Unplugged';
  static const String bedsideBatteryLabel = 'Battery';
  static const String bedsideDimmedLabel = 'Screen Dimmed (1% OLED)';
  static const String bedsideKeepAwakeLabel = 'Keep-Awake Active';
  static const String bedsideStopReasonPrefix = 'Stop Reason';
  static const String bedsideNoJobHint = 'Enqueue or select an active job to start Bedside Mode.';

  static String jobStatusLabel(BatchJobStatus status) {
    return switch (status) {
      BatchJobStatus.queued => jobStatusQueued,
      BatchJobStatus.running => jobStatusRunning,
      BatchJobStatus.paused => jobStatusPaused,
      BatchJobStatus.thermalPaused => jobStatusThermalPaused,
      BatchJobStatus.awaitingTrash => jobStatusAwaitingTrash,
      BatchJobStatus.completed => jobStatusCompleted,
      BatchJobStatus.cancelled => jobStatusCancelled,
      BatchJobStatus.failed => jobStatusFailed,
    };
  }

  static String itemStatusLabel(BatchItemStatus status) {
    return switch (status) {
      BatchItemStatus.queued => itemStatusQueued,
      BatchItemStatus.running => itemStatusRunning,
      BatchItemStatus.committed => itemStatusCommitted,
      BatchItemStatus.skippedNoGain => itemStatusSkippedNoGain,
      BatchItemStatus.failed => itemStatusFailed,
      BatchItemStatus.cancelled => itemStatusCancelled,
    };
  }

  static String triggerLabel(BatchJobTrigger trigger) {
    return switch (trigger) {
      BatchJobTrigger.manual => triggerManual,
      BatchJobTrigger.overnight => triggerOvernight,
      BatchJobTrigger.bedside => triggerBedside,
    };
  }

  static String thermalLabel(
    BatchThermalState state, {
    int cooldownSecondsRemaining = 0,
  }) {
    final base = switch (state) {
      BatchThermalState.nominal => thermalNominal,
      BatchThermalState.fair => thermalFair,
      BatchThermalState.serious => thermalSerious,
      BatchThermalState.critical => thermalCritical,
    };
    if (cooldownSecondsRemaining > 0) {
      return '$base ($cooldownSecondsRemaining$thermalCooldownSuffix)';
    }
    return base;
  }

  static String trashOutcomeMessage(TrashOutcomeStatus status) {
    return switch (status) {
      TrashOutcomeStatus.trashed => trashOutcomeTrashed,
      TrashOutcomeStatus.userCancelled => trashOutcomeUserCancelled,
      TrashOutcomeStatus.requiresManualConfirmation =>
        trashOutcomeRequiresManualConfirmation,
      TrashOutcomeStatus.permissionDenied => trashOutcomePermissionDenied,
      TrashOutcomeStatus.nothingToTrash => trashOutcomeNothingToTrash,
      TrashOutcomeStatus.failed => trashOutcomeFailed,
    };
  }

  static String safetyNetTrashStatusLabel(SafetyNetTrashStatus status) {
    return switch (status) {
      SafetyNetTrashStatus.pending => safetyNetStatusPending,
      SafetyNetTrashStatus.trashed => safetyNetStatusTrashed,
      SafetyNetTrashStatus.partial => safetyNetStatusPartial,
      SafetyNetTrashStatus.userCancelled => safetyNetStatusUserCancelled,
      SafetyNetTrashStatus.manualRequired => safetyNetStatusManualRequired,
    };
  }
}
