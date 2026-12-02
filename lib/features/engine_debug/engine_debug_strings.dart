abstract final class EngineDebugStrings {
  static const String appTitle = 'AeroShrink';
  static const String screenTitle = 'Phase 1 Engine Debug Harness';
  static const String offlineBadge = '100% Offline Hardware Engine';

  static const String thermalSectionTitle = 'Live Thermal Monitor';
  static const String refreshThermalButton = 'Refresh';
  static const String thermalNominal = 'Nominal';
  static const String thermalFair = 'Fair (Throttle 1x)';
  static const String thermalSerious = 'Serious (Cool-down)';
  static const String thermalCritical = 'Critical (Paused)';

  static const String preflightSectionTitle = 'StorageGuard Preflight (1.5x)';
  static const String preflightSizeMbLabel = 'Simulated Input Size (MB)';
  static const String preflightCheckButton = 'Check Preflight';
  static const String preflightStatusPass = 'PASS — Enough Space';
  static const String preflightStatusFail = 'FAIL — Insufficient Storage';
  static const String preflightAvailableLabel = 'Available';
  static const String preflightRequiredLabel = 'Required (1.5x)';
  static const String preflightNotChecked = 'Not checked yet';

  static const String cleanupSectionTitle = 'Scratch Sandbox (aeroshrink_work/)';
  static const String cleanupButton = 'Cleanup All Temp Files';
  static const String cleanupReclaimedPrefix = 'Reclaimed';
  static const String cleanupPickerClearedYes = 'FilePicker temp cache cleared';
  static const String cleanupPickerClearedNo = 'FilePicker cache clear skipped/unavailable';

  static const String runnerSectionTitle = 'Media Compression Runner';
  static const String pickMediaButton = 'Pick Media File';
  static const String manualPathLabel = 'Direct File Path (e.g. /data/local/tmp/sample.mp4)';
  static const String applyPathButton = 'Use Path';
  static const String noFileSelected = 'No media file selected';
  static const String selectedFileLabel = 'Selected File';

  static const String mediaTypeLabel = 'Media Type';
  static const String presetLabel = 'Preset';
  static const String outputFormatLabel = 'Output Format';
  static const String stripPrivacyLabel = 'Strip Privacy Metadata (GPS / Camera)';
  static const String muteAudioLabel = 'Mute Audio';
  static const String targetSizeBytesLabel = 'Target Size Bytes (optional)';
  static const String maxDimensionPxLabel = 'Max Dimension px (optional)';

  static const String runButton = 'Run compressMedia';
  static const String cancelButton = 'Cancel Task';
  static const String probeBusyButton = 'Probe 2nd Video (Busy Check)';

  static const String presetChipWhatsApp16Mb = 'WhatsApp 16 MB';
  static const String presetChipGmail25Mb = 'Gmail 25 MB';
  static const String presetChipId100Kb = 'ID 100 KB';

  static const String liveProgressPrefix = 'Encoding Progress';
  static const String liveTaskPrefix = 'Active Task';
  static const String liveEventsSuffix = 'events';

  static const String concurrencyProbeSectionTitle =
      'Concurrency Lock Probe (Max 1 Video)';

  static const String resultSectionTitle = 'Compression Result & Video Telemetry';
  static const String resultTaskId = 'Task ID';
  static const String resultOriginalSize = 'Original Size';
  static const String resultCompressedSize = 'Compressed Size';
  static const String resultPercentSaved = '% Saved';
  static const String resultCompressionRatio = 'Compression Ratio';
  static const String resultDurationMs = 'Duration';
  static const String resultThroughput = 'Input Throughput';
  static const String resultProgressEvents = 'Progress Updates';
  static const String resultTargetAccuracy = 'Target Accuracy';
  static const String resultStatus = 'Status';
  static const String resultErrorCode = 'Error Code';
  static const String resultOutputPath = 'Output Temp Path';
  static const String resultOutputMime = 'Output MIME Type';
  static const String resultErrorMessage = 'Message';
  static const String notApplicable = 'N/A';

  static const String invalidNumberError = 'Please enter a valid non-negative integer.';
  static const String emptyPathError = 'Please enter a non-empty file path.';
  static const String missingSelectedFileError = 'Select a media file or enter a file path first.';
}
