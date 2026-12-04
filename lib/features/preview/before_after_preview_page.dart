import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/contracts/media_scanner_gateway.dart';
import '../../core/generated/media_scanner_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../bloat_radar/format_bytes.dart';

class BeforeAfterPreviewPage extends StatefulWidget {
  const BeforeAfterPreviewPage({
    required this.scanner,
    required this.assetId,
    required this.kind,
    required this.preset,
    super.key,
  });

  final MediaScannerGateway scanner;
  final String assetId;
  final ScanMediaKind kind;
  final ScanPreviewPreset preset;

  @override
  State<BeforeAfterPreviewPage> createState() => _BeforeAfterPreviewPageState();
}

class _BeforeAfterPreviewPageState extends State<BeforeAfterPreviewPage> {
  PreviewResult? _result;
  String? _error;
  bool _loading = true;
  double _split = 0.5;
  int? _beforeTextureId;
  int? _afterTextureId;
  bool get _isVideo =>
      widget.kind == ScanMediaKind.video ||
      widget.kind == ScanMediaKind.motionPhoto ||
      widget.kind == ScanMediaKind.livePhoto;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      final result = await widget.scanner.prepareBeforeAfterPreview(
        PreviewRequest(
          assetId: widget.assetId,
          kind: widget.kind,
          preset: widget.preset,
        ),
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _loading = false;
        if (result.status == ScanPreviewStatus.failed) {
          _error = result.errorMessage ?? 'Preview failed';
        }
      });
      if (_isVideo &&
          result.status == ScanPreviewStatus.success &&
          result.beforeDisplayPath != null &&
          result.afterTempPath != null) {
        await _bindTextures(
          beforePath: result.beforeDisplayPath!,
          afterPath: result.afterTempPath!,
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _bindTextures({
    required String beforePath,
    required String afterPath,
  }) async {
    final before = await widget.scanner.createPreviewTexture();
    final after = await widget.scanner.createPreviewTexture();
    await widget.scanner.setPreviewTextureSource(before.textureId, beforePath);
    await widget.scanner.setPreviewTextureSource(after.textureId, afterPath);
    await widget.scanner.playPreviewTexture(before.textureId);
    await widget.scanner.playPreviewTexture(after.textureId);
    if (!mounted) {
      await widget.scanner.disposePreviewTexture(before.textureId);
      await widget.scanner.disposePreviewTexture(after.textureId);
      return;
    }
    setState(() {
      _beforeTextureId = before.textureId;
      _afterTextureId = after.textureId;
    });
  }

  Future<void> _cleanup() async {
    await widget.scanner.cancelPreview(widget.assetId);
    final beforeId = _beforeTextureId;
    final afterId = _afterTextureId;
    _beforeTextureId = null;
    _afterTextureId = null;
    if (beforeId != null) {
      await widget.scanner.pausePreviewTexture(beforeId);
      await widget.scanner.disposePreviewTexture(beforeId);
    }
    if (afterId != null) {
      await widget.scanner.pausePreviewTexture(afterId);
      await widget.scanner.disposePreviewTexture(afterId);
    }
    await widget.scanner.cleanupPreviewTemps();
  }

  @override
  void dispose() {
    unawaited(_cleanup());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        unawaited(_cleanup());
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.previewQuality),
          actions: [
            TextButton(
              onPressed: () {
                unawaited(_cleanup());
                Navigator.of(context).maybePop();
              },
              child: Text(s.closePreview),
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!))
                : _buildBody(s),
      ),
    );
  }

  Widget _buildBody(AeroShrinkStrings s) {
    final result = _result!;
    final badge =
        '${formatBytes(result.originalSizeBytes)} → ${formatBytes(result.compressedSizeBytes)} '
        '(${(result.savedRatio * 100).toStringAsFixed(0)}%)';
    final skipped = result.status == ScanPreviewStatus.skippedNoGain;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Chip(
            label: Text(
              skipped ? 'skippedNoGain — $badge' : badge,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final splitX = width * _split;
              return GestureDetector(
                onHorizontalDragUpdate: (details) {
                  setState(() {
                    _split = (details.localPosition.dx / width).clamp(0.0, 1.0);
                  });
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _mediaLayer(
                      path: result.beforeDisplayPath,
                      textureId: _beforeTextureId,
                      label: s.before,
                    ),
                    ClipRect(
                      clipper: _SplitClipper(_split),
                      child: _mediaLayer(
                        path: result.afterTempPath ?? result.beforeDisplayPath,
                        textureId: _afterTextureId,
                        label: s.after,
                      ),
                    ),
                    Positioned(
                      left: splitX - 1,
                      top: 0,
                      bottom: 0,
                      child: Container(width: 2, color: Colors.white),
                    ),
                    Positioned(
                      left: splitX - 18,
                      top: 0,
                      bottom: 0,
                      child: const Center(
                        child: Icon(Icons.drag_handle, color: Colors.white),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _mediaLayer({
    required String? path,
    required int? textureId,
    required String label,
  }) {
    Widget child;
    if (_isVideo && textureId != null) {
      child = Texture(textureId: textureId);
    } else if (path != null && File(path).existsSync()) {
      child = Image.file(File(path), fit: BoxFit.contain);
    } else {
      child = const ColoredBox(color: Colors.black26);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: Colors.black, child: Center(child: child)),
        Positioned(
          left: 12,
          top: 12,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(label, style: const TextStyle(color: Colors.white)),
            ),
          ),
        ),
      ],
    );
  }
}

class _SplitClipper extends CustomClipper<Rect> {
  _SplitClipper(this.fraction);

  final double fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(covariant _SplitClipper oldClipper) =>
      oldClipper.fraction != fraction;
}
