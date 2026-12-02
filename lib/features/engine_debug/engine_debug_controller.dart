import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/contracts/media_engine_gateway.dart';
import '../../core/generated/media_engine_api.g.dart';
import 'engine_debug_strings.dart';

typedef FileInspector = Future<PickedMediaInfo> Function(String path);

Future<PickedMediaInfo> defaultFileInspector(String path) async {
  final file = File(path);
  final exists = await file.exists();
  final size = exists ? await file.length() : 0;
  final normalized = path.replaceAll('\\', '/');
  final name = normalized.split('/').lastWhere(
        (segment) => segment.isNotEmpty,
        orElse: () => path,
      );
  return PickedMediaInfo(path: path, name: name, sizeBytes: size);
}

final class EngineDebugController extends ChangeNotifier {
  EngineDebugController({
    required MediaEngineGateway gateway,
    required DebugMediaFilePicker filePicker,
    FileInspector fileInspector = defaultFileInspector,
  })  : _gateway = gateway,
        _filePicker = filePicker,
        _fileInspector = fileInspector;

  final MediaEngineGateway _gateway;
  final DebugMediaFilePicker _filePicker;
  final FileInspector _fileInspector;

  StreamSubscription<DeviceThermalLevel>? _thermalSubscription;
  StreamSubscription<ProgressEvent>? _progressSubscription;

  DeviceThermalLevel _thermalLevel = DeviceThermalLevel.nominal;
  bool _isLoadingThermal = false;
  String? _thermalError;

  StorageCheckResult? _preflightResult;
  bool _isCheckingPreflight = false;
  String? _preflightError;
  int _preflightInputBytes = 100 * 1024 * 1024;

  int? _lastReclaimedBytes;
  bool? _filePickerCacheCleared;
  bool _isCleaningTemp = false;
  String? _cleanupError;

  PickedMediaInfo? _selectedMedia;
  MediaType _mediaType = MediaType.image;
  CompressionPreset _preset = CompressionPreset.smartBalance;
  OutputFormat _outputFormat = OutputFormat.autoOptimal;
  bool _stripPrivacyMetadata = false;
  bool _muteAudio = false;
  int? _targetSizeBytes;
  int? _maxDimensionPx;

  bool _isRunning = false;
  double _progress = 0.0;
  int _progressUpdateCount = 0;
  int _lastProgressUpdateCount = 0;
  String? _activeTaskId;
  CompressionResult? _lastResult;
  CompressionPreset? _lastRunPreset;
  int? _lastRunTargetSizeBytes;
  CompressionResult? _concurrencyProbeResult;
  bool _isProbingConcurrency = false;
  String? _runError;

  int _taskCounter = 0;
  bool _isDisposed = false;

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  DeviceThermalLevel get thermalLevel => _thermalLevel;
  bool get isLoadingThermal => _isLoadingThermal;
  String? get thermalError => _thermalError;

  StorageCheckResult? get preflightResult => _preflightResult;
  bool get isCheckingPreflight => _isCheckingPreflight;
  String? get preflightError => _preflightError;
  int get preflightInputBytes => _preflightInputBytes;

  int? get lastReclaimedBytes => _lastReclaimedBytes;
  bool? get filePickerCacheCleared => _filePickerCacheCleared;
  bool get isCleaningTemp => _isCleaningTemp;
  String? get cleanupError => _cleanupError;

  PickedMediaInfo? get selectedMedia => _selectedMedia;
  MediaType get mediaType => _mediaType;
  CompressionPreset get preset => _preset;
  OutputFormat get outputFormat => _outputFormat;
  bool get stripPrivacyMetadata => _stripPrivacyMetadata;
  bool get muteAudio => _muteAudio;
  int? get targetSizeBytes => _targetSizeBytes;
  int? get maxDimensionPx => _maxDimensionPx;

  bool get isRunning => _isRunning;
  double get progress => _progress;
  int get progressUpdateCount => _progressUpdateCount;
  int get lastProgressUpdateCount => _lastProgressUpdateCount;
  String? get activeTaskId => _activeTaskId;
  CompressionResult? get lastResult => _lastResult;
  CompressionResult? get concurrencyProbeResult => _concurrencyProbeResult;
  bool get isProbingConcurrency => _isProbingConcurrency;
  String? get runError => _runError;

  double? get savedPercent {
    final result = _lastResult;
    if (result == null ||
        result.status != CompressionStatus.success ||
        result.originalSizeBytes <= 0) {
      return null;
    }
    final savedBytes = result.originalSizeBytes - result.compressedSizeBytes;
    return (savedBytes / result.originalSizeBytes) * 100.0;
  }

  double? get compressionRatio {
    final result = _lastResult;
    if (result == null ||
        result.status != CompressionStatus.success ||
        result.originalSizeBytes <= 0 ||
        result.compressedSizeBytes <= 0) {
      return null;
    }
    return result.originalSizeBytes / result.compressedSizeBytes;
  }

  double? get throughputMbPerSec {
    final result = _lastResult;
    if (result == null ||
        result.status != CompressionStatus.success ||
        result.originalSizeBytes <= 0 ||
        result.durationMs <= 0) {
      return null;
    }
    final mb = result.originalSizeBytes / (1024.0 * 1024.0);
    final seconds = result.durationMs / 1000.0;
    return mb / seconds;
  }

  String? get targetAccuracySummary {
    final result = _lastResult;
    final target = _lastRunTargetSizeBytes;
    if (result == null ||
        _lastRunPreset != CompressionPreset.targetSize ||
        target == null ||
        target <= 0 ||
        result.status != CompressionStatus.success) {
      return null;
    }
    final deltaPct = ((result.compressedSizeBytes - target) / target) * 100.0;
    final sign = deltaPct >= 0 ? '+' : '';
    final pass = result.compressedSizeBytes <= target &&
        result.compressedSizeBytes >= (target * 0.85).floor();
    final windowTag = result.compressedSizeBytes > target
        ? 'OVER TARGET'
        : (pass ? 'PASS [-15%, 0%]' : 'UNDER TARGET');
    return '$sign${deltaPct.toStringAsFixed(1)}% ($windowTag)';
  }

  Future<void> initialize() async {
    _ensureListenersAttached();

    await Future.wait(<Future<void>>[
      refreshThermalLevel(),
      checkPreflightBytes(_preflightInputBytes),
    ]);
  }

  void _ensureListenersAttached() {
    _thermalSubscription ??= _gateway.thermalLevelStream.listen((level) {
      _thermalLevel = level;
      _thermalError = null;
      _safeNotify();
    });

    _progressSubscription ??= _gateway.progressStream.listen((event) {
      if (event.taskId == _activeTaskId) {
        final clamped = event.progress.clamp(0.0, 1.0);
        if (clamped >= _progress) {
          _progress = clamped;
        }
        _progressUpdateCount += 1;
        _safeNotify();
      }
    });
  }

  Future<void> refreshThermalLevel() async {
    _isLoadingThermal = true;
    _thermalError = null;
    _safeNotify();
    try {
      _thermalLevel = await _gateway.getThermalLevel();
    } catch (error) {
      _thermalError = error.toString();
    } finally {
      _isLoadingThermal = false;
      _safeNotify();
    }
  }

  Future<void> checkPreflightFromMbText(String rawMb) async {
    final parsed = int.tryParse(rawMb.trim());
    if (parsed == null || parsed < 0) {
      _preflightError = EngineDebugStrings.invalidNumberError;
      _safeNotify();
      return;
    }
    await checkPreflightBytes(parsed * 1024 * 1024);
  }

  Future<void> checkPreflightBytes(int bytes) async {
    if (bytes < 0) {
      _preflightError = EngineDebugStrings.invalidNumberError;
      _safeNotify();
      return;
    }
    _preflightInputBytes = bytes;
    _isCheckingPreflight = true;
    _preflightError = null;
    _safeNotify();
    try {
      _preflightResult = await _gateway.checkStoragePreflight(bytes);
    } catch (error) {
      _preflightError = error.toString();
    } finally {
      _isCheckingPreflight = false;
      _safeNotify();
    }
  }

  Future<void> cleanupTempFiles() async {
    _isCleaningTemp = true;
    _cleanupError = null;
    _safeNotify();
    try {
      final reclaimed = await _gateway.cleanupAllTempFiles();
      final pickerCleared = await _filePicker.clearTemporaryFiles();
      _lastReclaimedBytes = reclaimed;
      _filePickerCacheCleared = pickerCleared;
    } catch (error) {
      _cleanupError = error.toString();
    } finally {
      _isCleaningTemp = false;
      _safeNotify();
    }
  }

  Future<void> pickMediaFile() async {
    _runError = null;
    _safeNotify();
    try {
      final picked = await _filePicker.pickMedia();
      if (picked != null) {
        _setSelectedMedia(picked);
      }
    } catch (error) {
      _runError = error.toString();
      _safeNotify();
    }
  }

  Future<void> applyManualFilePath(String rawPath) async {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      _runError = EngineDebugStrings.emptyPathError;
      _safeNotify();
      return;
    }
    _runError = null;
    try {
      final info = await _fileInspector(trimmed);
      _setSelectedMedia(info);
    } catch (error) {
      _runError = error.toString();
      _safeNotify();
    }
  }

  void setMediaType(MediaType value) {
    _mediaType = value;
    _safeNotify();
  }

  void setPreset(CompressionPreset value) {
    _preset = value;
    _safeNotify();
  }

  void setOutputFormat(OutputFormat value) {
    _outputFormat = value;
    _safeNotify();
  }

  void setStripPrivacyMetadata(bool value) {
    _stripPrivacyMetadata = value;
    _safeNotify();
  }

  void setMuteAudio(bool value) {
    _muteAudio = value;
    _safeNotify();
  }

  void setTargetSizeBytesFromText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      _targetSizeBytes = null;
      _runError = null;
    } else {
      final parsed = int.tryParse(trimmed);
      if (parsed == null || parsed <= 0) {
        _targetSizeBytes = null;
        _runError = EngineDebugStrings.invalidNumberError;
      } else {
        _targetSizeBytes = parsed;
        _runError = null;
      }
    }
    _safeNotify();
  }

  void setMaxDimensionPxFromText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      _maxDimensionPx = null;
      _runError = null;
    } else {
      final parsed = int.tryParse(trimmed);
      if (parsed == null || parsed <= 0) {
        _maxDimensionPx = null;
        _runError = EngineDebugStrings.invalidNumberError;
      } else {
        _maxDimensionPx = parsed;
        _runError = null;
      }
    }
    _safeNotify();
  }

  void applyTargetSizePreset(int bytes) {
    if (bytes <= 0) {
      return;
    }
    _preset = CompressionPreset.targetSize;
    _targetSizeBytes = bytes;
    _runError = null;
    _safeNotify();
  }

  Future<void> runCompression() async {
    if (_isRunning || _isDisposed) {
      return;
    }
    final media = _selectedMedia;
    if (media == null) {
      _runError = EngineDebugStrings.missingSelectedFileError;
      _safeNotify();
      return;
    }

    _ensureListenersAttached();
    _taskCounter += 1;
    final taskId = 'dbg_${DateTime.now().millisecondsSinceEpoch}_$_taskCounter';

    _isRunning = true;
    _progress = 0.0;
    _progressUpdateCount = 0;
    _activeTaskId = taskId;
    _concurrencyProbeResult = null;
    _lastRunPreset = _preset;
    _lastRunTargetSizeBytes = _targetSizeBytes;
    _runError = null;
    _safeNotify();

    try {
      final request = CompressionRequest(
        taskId: taskId,
        inputPath: media.path,
        mediaType: _mediaType,
        preset: _preset,
        outputFormat: _outputFormat,
        stripPrivacyMetadata: _stripPrivacyMetadata,
        targetSizeBytes: _targetSizeBytes,
        maxDimensionPx: _maxDimensionPx,
        muteAudio: _muteAudio,
      );
      final result = await _gateway.compressMedia(request);
      _lastResult = result;
      _lastProgressUpdateCount = _progressUpdateCount;
      if (result.status == CompressionStatus.success) {
        _progress = 1.0;
      }
    } catch (error) {
      _runError = error.toString();
    } finally {
      _isRunning = false;
      _activeTaskId = null;
      _safeNotify();
    }
  }

  Future<void> probeOverlappingVideoCall() async {
    if (!_isRunning || _isProbingConcurrency || _isDisposed) {
      return;
    }
    final media = _selectedMedia;
    if (media == null) {
      return;
    }

    _isProbingConcurrency = true;
    _safeNotify();
    try {
      _taskCounter += 1;
      final probeTaskId =
          'dbg_busy_${DateTime.now().millisecondsSinceEpoch}_$_taskCounter';
      final probeRequest = CompressionRequest(
        taskId: probeTaskId,
        inputPath: media.path,
        mediaType: MediaType.video,
        preset: CompressionPreset.smartBalance,
        outputFormat: OutputFormat.autoOptimal,
        stripPrivacyMetadata: false,
      );
      _concurrencyProbeResult = await _gateway.compressMedia(probeRequest);
    } catch (error) {
      _runError = error.toString();
    } finally {
      _isProbingConcurrency = false;
      _safeNotify();
    }
  }

  Future<void> cancelActiveTask() async {
    final taskId = _activeTaskId;
    if (taskId == null) {
      return;
    }
    try {
      await _gateway.cancelTask(taskId);
    } catch (error) {
      _runError = error.toString();
      _safeNotify();
    }
  }

  void _setSelectedMedia(PickedMediaInfo info) {
    _selectedMedia = info;
    _mediaType = _inferMediaType(info.path);
    _runError = null;
    _safeNotify();
  }

  static MediaType _inferMediaType(String path) {
    final lower = path.toLowerCase();
    const videoExts = <String>['.mp4', '.mov', '.m4v', '.mkv', '.3gp', '.webm'];
    for (final ext in videoExts) {
      if (lower.endsWith(ext)) {
        return MediaType.video;
      }
    }
    return MediaType.image;
  }

  @override
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _thermalSubscription?.cancel();
    _progressSubscription?.cancel();
    super.dispose();
  }
}
