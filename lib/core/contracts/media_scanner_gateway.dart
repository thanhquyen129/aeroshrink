import 'dart:async';

import 'package:flutter/services.dart';

import '../generated/media_scanner_api.g.dart';

abstract interface class MediaScannerGateway {
  Future<LibraryAccessLevel> requestLibraryAccess();
  Future<LibraryAccessLevel> getLibraryAccessLevel();
  Future<LibraryAccessLevel> openLimitedLibraryPicker();
  Future<LibraryScanSummary> scanLibraryHeaders();
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit);
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds);
  Future<List<ThumbnailResult>> loadThumbnails(List<ThumbnailRequest> requests);
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request);
  Future<void> cancelPreview(String assetId);
  Future<int> cleanupPreviewTemps();
  Future<PreviewTextureHandle> createPreviewTexture();
  Future<void> setPreviewTextureSource(int textureId, String absolutePath);
  Future<void> playPreviewTexture(int textureId);
  Future<void> pausePreviewTexture(int textureId);
  Future<void> disposePreviewTexture(int textureId);

  Stream<({double progress, int itemsIndexed})> get scanProgressStream;
  Stream<LibraryAccessLevel> get accessLevelStream;

  void dispose();
}

final class PigeonMediaScannerGateway
    implements MediaScannerGateway, MediaScannerProgressApi {
  PigeonMediaScannerGateway({
    MediaScannerHostApi? hostApi,
    BinaryMessenger? binaryMessenger,
  })  : _hostApi =
            hostApi ?? MediaScannerHostApi(binaryMessenger: binaryMessenger),
        _binaryMessenger = binaryMessenger {
    MediaScannerProgressApi.setUp(this, binaryMessenger: _binaryMessenger);
  }

  final MediaScannerHostApi _hostApi;
  final BinaryMessenger? _binaryMessenger;
  final StreamController<({double progress, int itemsIndexed})>
      _scanProgressController =
      StreamController<({double progress, int itemsIndexed})>.broadcast();
  final StreamController<LibraryAccessLevel> _accessController =
      StreamController<LibraryAccessLevel>.broadcast();
  bool _disposed = false;

  @override
  Stream<({double progress, int itemsIndexed})> get scanProgressStream =>
      _scanProgressController.stream;

  @override
  Stream<LibraryAccessLevel> get accessLevelStream => _accessController.stream;

  @override
  Future<LibraryAccessLevel> requestLibraryAccess() =>
      _hostApi.requestLibraryAccess();

  @override
  Future<LibraryAccessLevel> getLibraryAccessLevel() async =>
      _hostApi.getLibraryAccessLevel();

  @override
  Future<LibraryAccessLevel> openLimitedLibraryPicker() =>
      _hostApi.openLimitedLibraryPicker();

  @override
  Future<LibraryScanSummary> scanLibraryHeaders() =>
      _hostApi.scanLibraryHeaders();

  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit) async =>
      _hostApi.fetchHeaderChunk(offset, limit);

  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds) =>
      _hostApi.enrichHeaderSizes(assetIds);

  @override
  Future<List<ThumbnailResult>> loadThumbnails(
    List<ThumbnailRequest> requests,
  ) =>
      _hostApi.loadThumbnails(requests);

  @override
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) =>
      _hostApi.prepareBeforeAfterPreview(request);

  @override
  Future<void> cancelPreview(String assetId) async =>
      _hostApi.cancelPreview(assetId);

  @override
  Future<int> cleanupPreviewTemps() async => _hostApi.cleanupPreviewTemps();

  @override
  Future<PreviewTextureHandle> createPreviewTexture() async =>
      _hostApi.createPreviewTexture();

  @override
  Future<void> setPreviewTextureSource(
    int textureId,
    String absolutePath,
  ) async =>
      _hostApi.setPreviewTextureSource(textureId, absolutePath);

  @override
  Future<void> playPreviewTexture(int textureId) async =>
      _hostApi.playPreviewTexture(textureId);

  @override
  Future<void> pausePreviewTexture(int textureId) async =>
      _hostApi.pausePreviewTexture(textureId);

  @override
  Future<void> disposePreviewTexture(int textureId) async =>
      _hostApi.disposePreviewTexture(textureId);

  @override
  void onScanProgress(double progress, int itemsIndexed) {
    if (!_disposed && !_scanProgressController.isClosed) {
      _scanProgressController
          .add((progress: progress, itemsIndexed: itemsIndexed));
    }
  }

  @override
  void onAccessLevelChanged(LibraryAccessLevel level) {
    if (!_disposed && !_accessController.isClosed) {
      _accessController.add(level);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    MediaScannerProgressApi.setUp(null, binaryMessenger: _binaryMessenger);
    _scanProgressController.close();
    _accessController.close();
  }
}
