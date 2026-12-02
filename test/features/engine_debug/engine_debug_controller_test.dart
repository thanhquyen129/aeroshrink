import 'dart:async';

import 'package:aeroshrink/core/contracts/media_engine_gateway.dart';
import 'package:aeroshrink/core/generated/media_engine_api.g.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:flutter_test/flutter_test.dart';

final class FakeMediaEngineGateway implements MediaEngineGateway {
  final StreamController<ProgressEvent> progressController =
      StreamController<ProgressEvent>.broadcast();
  final StreamController<DeviceThermalLevel> thermalController =
      StreamController<DeviceThermalLevel>.broadcast();

  DeviceThermalLevel thermalLevelToReturn = DeviceThermalLevel.nominal;
  StorageCheckResult preflightToReturn = StorageCheckResult(
    hasEnoughSpace: true,
    availableBytes: 500 * 1024 * 1024,
    requiredBytes: 150 * 1024 * 1024,
  );
  int reclaimedBytesToReturn = 4096;
  CompressionResult? compressResultToReturn;
  CompressionResult? overlappingVideoProbeResultToReturn;
  CompressionRequest? lastCompressRequest;
  int compressCallCount = 0;
  String? lastCancelledTaskId;
  int? lastPreflightInputBytes;
  Completer<CompressionResult>? pendingCompressCompleter;

  @override
  Stream<ProgressEvent> get progressStream => progressController.stream;

  @override
  Stream<DeviceThermalLevel> get thermalLevelStream => thermalController.stream;

  @override
  Future<DeviceThermalLevel> getThermalLevel() async => thermalLevelToReturn;

  @override
  Future<StorageCheckResult> checkStoragePreflight(
    int inputFileSizeBytes,
  ) async {
    lastPreflightInputBytes = inputFileSizeBytes;
    return preflightToReturn;
  }

  @override
  Future<int> cleanupAllTempFiles() async => reclaimedBytesToReturn;

  @override
  Future<CompressionResult> compressMedia(CompressionRequest request) async {
    compressCallCount += 1;
    lastCompressRequest = request;
    if (request.taskId.startsWith('dbg_busy_') &&
        overlappingVideoProbeResultToReturn != null) {
      return overlappingVideoProbeResultToReturn!;
    }
    if (pendingCompressCompleter != null && compressCallCount == 1) {
      return pendingCompressCompleter!.future;
    }
    return compressResultToReturn ??
        CompressionResult(
          taskId: request.taskId,
          status: CompressionStatus.failed,
          originalSizeBytes: 1000,
          compressedSizeBytes: 0,
          durationMs: 5,
          errorCode: CompressionErrorCode.unsupportedCodec,
          errorMessage: 'Phase 1 stub',
        );
  }

  @override
  Future<void> cancelTask(String taskId) async {
    lastCancelledTaskId = taskId;
  }

  @override
  void dispose() {
    progressController.close();
    thermalController.close();
  }
}

final class FakeDebugFilePicker implements DebugMediaFilePicker {
  PickedMediaInfo? mediaToReturn;
  bool clearReturnValue = true;
  int clearCalls = 0;

  @override
  Future<PickedMediaInfo?> pickMedia() async => mediaToReturn;

  @override
  Future<bool> clearTemporaryFiles() async {
    clearCalls += 1;
    return clearReturnValue;
  }
}

void main() {
  late FakeMediaEngineGateway gateway;
  late FakeDebugFilePicker picker;
  late EngineDebugController controller;

  setUp(() {
    gateway = FakeMediaEngineGateway();
    picker = FakeDebugFilePicker();
    controller = EngineDebugController(
      gateway: gateway,
      filePicker: picker,
      fileInspector: (path) async => PickedMediaInfo(
        path: path,
        name: path.split('/').last,
        sizeBytes: 2048,
      ),
    );
  });

  tearDown(() {
    controller.dispose();
    gateway.dispose();
  });

  test('initialize fetches thermal level, preflight, and listens to live thermal changes', () async {
    gateway.thermalLevelToReturn = DeviceThermalLevel.fair;
    await controller.initialize();

    expect(controller.thermalLevel, DeviceThermalLevel.fair);
    expect(gateway.lastPreflightInputBytes, 100 * 1024 * 1024);
    expect(controller.preflightResult?.hasEnoughSpace, isTrue);

    gateway.thermalController.add(DeviceThermalLevel.serious);
    await Future<void>.delayed(Duration.zero);
    expect(controller.thermalLevel, DeviceThermalLevel.serious);
  });

  test('cleanupTempFiles invokes both native cleanup and FilePicker cache clear', () async {
    gateway.reclaimedBytesToReturn = 12345;
    picker.clearReturnValue = true;

    await controller.cleanupTempFiles();

    expect(controller.lastReclaimedBytes, 12345);
    expect(controller.filePickerCacheCleared, isTrue);
    expect(picker.clearCalls, 1);
  });

  test('applyManualFilePath infers video MediaType and rejects empty input', () async {
    await controller.applyManualFilePath('   ');
    expect(controller.runError, isNotNull);

    await controller.applyManualFilePath('/data/local/tmp/clip.mp4');
    expect(controller.runError, isNull);
    expect(controller.selectedMedia?.path, '/data/local/tmp/clip.mp4');
    expect(controller.mediaType, MediaType.video);
  });

  test('runCompression calculates savedPercent and handles progress + cancel', () async {
    await controller.initialize();
    picker.mediaToReturn = const PickedMediaInfo(
      path: '/tmp/photo.jpg',
      name: 'photo.jpg',
      sizeBytes: 1000,
    );
    await controller.pickMediaFile();
    expect(controller.mediaType, MediaType.image);

    final completer = Completer<CompressionResult>();
    gateway.pendingCompressCompleter = completer;

    final future = controller.runCompression();
    expect(controller.isRunning, isTrue);
    final taskId = controller.activeTaskId!;

    gateway.progressController.add((taskId: taskId, progress: 0.6));
    await Future<void>.delayed(Duration.zero);
    expect(controller.progress, 0.6);

    await controller.cancelActiveTask();
    expect(gateway.lastCancelledTaskId, taskId);

    completer.complete(
      CompressionResult(
        taskId: taskId,
        status: CompressionStatus.success,
        originalSizeBytes: 1000,
        compressedSizeBytes: 250,
        durationMs: 42,
        errorCode: CompressionErrorCode.none,
        outputTempPath: '/cache/aeroshrink_work/out.jpg',
        outputMimeType: 'image/jpeg',
      ),
    );
    await future;

    expect(controller.isRunning, isFalse);
    expect(controller.savedPercent, closeTo(75.0, 0.001));
    expect(controller.lastResult?.status, CompressionStatus.success);
  });

  test('savedPercent returns null when originalSizeBytes is zero', () async {
    await controller.applyManualFilePath('/tmp/empty.jpg');
    gateway.compressResultToReturn = CompressionResult(
      taskId: 'dbg_1',
      status: CompressionStatus.failed,
      originalSizeBytes: 0,
      compressedSizeBytes: 0,
      durationMs: 1,
      errorCode: CompressionErrorCode.corruptedInput,
    );

    await controller.runCompression();
    expect(controller.savedPercent, isNull);
  });

  test('validates optional integer inputs and handles dispose while compression is in flight', () async {
    controller.setTargetSizeBytesFromText('abc');
    expect(controller.targetSizeBytes, isNull);
    expect(controller.runError, isNotNull);

    controller.setTargetSizeBytesFromText('1024');
    expect(controller.targetSizeBytes, 1024);
    expect(controller.runError, isNull);

    controller.setMaxDimensionPxFromText('-5');
    expect(controller.maxDimensionPx, isNull);
    expect(controller.runError, isNotNull);

    controller.setMaxDimensionPxFromText('1920');
    expect(controller.maxDimensionPx, 1920);
    expect(controller.runError, isNull);

    await controller.applyManualFilePath('/tmp/photo.jpg');
    final completer = Completer<CompressionResult>();
    gateway.pendingCompressCompleter = completer;

    final inFlight = controller.runCompression();
    controller.dispose();
    completer.complete(
      CompressionResult(
        taskId: 'dbg_disposed',
        status: CompressionStatus.failed,
        originalSizeBytes: 100,
        compressedSizeBytes: 0,
        durationMs: 1,
        errorCode: CompressionErrorCode.unsupportedCodec,
      ),
    );
    await inFlight;
  });

  test('enforces monotonic video progress, targetSize telemetry, and hardwareEncoderBusy probe', () async {
    await controller.initialize();
    await controller.applyManualFilePath('/data/local/tmp/4k60_sample.mp4');
    expect(controller.mediaType, MediaType.video);

    controller.applyTargetSizePreset(16 * 1024 * 1024);
    expect(controller.preset, CompressionPreset.targetSize);
    expect(controller.targetSizeBytes, 16 * 1024 * 1024);

    final completer = Completer<CompressionResult>();
    gateway.pendingCompressCompleter = completer;
    gateway.overlappingVideoProbeResultToReturn = CompressionResult(
      taskId: 'dbg_busy_test',
      status: CompressionStatus.failed,
      originalSizeBytes: 50 * 1024 * 1024,
      compressedSizeBytes: 0,
      durationMs: 1,
      errorCode: CompressionErrorCode.hardwareEncoderBusy,
      errorMessage: 'Max 1 concurrent video encode active.',
    );

    final runFuture = controller.runCompression();
    final activeId = controller.activeTaskId!;

    gateway.progressController.add((taskId: activeId, progress: 0.75));
    await Future<void>.delayed(Duration.zero);
    expect(controller.progress, closeTo(0.75, 0.001));

    // Regressing progress event must be clamped monotonically.
    gateway.progressController.add((taskId: activeId, progress: 0.40));
    await Future<void>.delayed(Duration.zero);
    expect(controller.progress, closeTo(0.75, 0.001));
    expect(controller.progressUpdateCount, 2);

    await controller.probeOverlappingVideoCall();
    expect(
      controller.concurrencyProbeResult?.errorCode,
      CompressionErrorCode.hardwareEncoderBusy,
    );

    completer.complete(
      CompressionResult(
        taskId: activeId,
        status: CompressionStatus.success,
        originalSizeBytes: 60 * 1024 * 1024,
        compressedSizeBytes: 15 * 1024 * 1024,
        durationMs: 4000,
        errorCode: CompressionErrorCode.none,
        outputTempPath: '/cache/aeroshrink_work/out.mp4',
        outputMimeType: 'video/mp4',
      ),
    );
    await runFuture;

    expect(controller.compressionRatio, closeTo(4.0, 0.01));
    expect(controller.throughputMbPerSec, closeTo(15.0, 0.01));
    expect(controller.lastProgressUpdateCount, 2);
    expect(controller.targetAccuracySummary, contains('PASS [-15%, 0%]'));
  });
}
