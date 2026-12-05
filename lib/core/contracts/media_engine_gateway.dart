import 'dart:async';

import 'package:flutter/services.dart';

import '../generated/media_engine_api.g.dart';

typedef ProgressEvent = ({String taskId, double progress});

abstract interface class MediaEngineGateway {
  Future<CompressionResult> compressMedia(CompressionRequest request);
  Future<void> cancelTask(String taskId);
  Future<StorageCheckResult> checkStoragePreflight(int inputFileSizeBytes);
  Future<DeviceThermalLevel> getThermalLevel();
  Future<int> cleanupAllTempFiles();
  Stream<ProgressEvent> get progressStream;
  Stream<DeviceThermalLevel> get thermalLevelStream;
  void dispose();
}

final class PigeonMediaEngineGateway
    implements MediaEngineGateway, MediaEngineProgressApi {
  PigeonMediaEngineGateway({
    MediaEngineHostApi? hostApi,
    BinaryMessenger? binaryMessenger,
  })  : _hostApi = hostApi ?? MediaEngineHostApi(binaryMessenger: binaryMessenger),
        _binaryMessenger = binaryMessenger {
    MediaEngineProgressApi.setUp(this, binaryMessenger: _binaryMessenger);
  }

  final MediaEngineHostApi _hostApi;
  final BinaryMessenger? _binaryMessenger;
  final StreamController<ProgressEvent> _progressController =
      StreamController<ProgressEvent>.broadcast();
  final StreamController<DeviceThermalLevel> _thermalController =
      StreamController<DeviceThermalLevel>.broadcast();
  bool _disposed = false;

  @override
  Stream<ProgressEvent> get progressStream => _progressController.stream;

  @override
  Stream<DeviceThermalLevel> get thermalLevelStream =>
      _thermalController.stream;

  @override
  Future<CompressionResult> compressMedia(CompressionRequest request) {
    return _hostApi.compressMedia(request);
  }

  @override
  Future<void> cancelTask(String taskId) {
    return _hostApi.cancelTask(taskId);
  }

  @override
  Future<StorageCheckResult> checkStoragePreflight(int inputFileSizeBytes) {
    return _hostApi.checkStoragePreflight(inputFileSizeBytes);
  }

  @override
  Future<DeviceThermalLevel> getThermalLevel() {
    return _hostApi.getThermalLevel();
  }

  @override
  Future<int> cleanupAllTempFiles() {
    return _hostApi.cleanupAllTempFiles();
  }

  @override
  void onProgress(String taskId, double progress) {
    if (!_disposed && !_progressController.isClosed) {
      _progressController.add((taskId: taskId, progress: progress));
    }
  }

  @override
  void onThermalLevelChanged(DeviceThermalLevel level) {
    if (!_disposed && !_thermalController.isClosed) {
      _thermalController.add(level);
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    MediaEngineProgressApi.setUp(null, binaryMessenger: _binaryMessenger);
    _progressController.close();
    _thermalController.close();
  }
}
