import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/generated/media_scanner_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../theme/aeroshrink_palette.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import '../bloat_radar/bloat_score.dart';
import '../bloat_radar/format_bytes.dart';
import 'before_after_preview_page.dart';

/// Full-screen quick preview with anti-OOM downsampled frames (maxEdge 1440).
class QuickLightboxPage extends StatefulWidget {
  const QuickLightboxPage({
    required this.controller,
    required this.assetId,
    super.key,
  });

  final BloatRadarController controller;
  final String assetId;

  @override
  State<QuickLightboxPage> createState() => _QuickLightboxPageState();
}

class _QuickLightboxPageState extends State<QuickLightboxPage> {
  Uint8List? _previewBytes;
  bool _loading = true;
  String? _errorKey;

  BloatRadarController get c => widget.controller;

  ScoredMediaItem? get _item => c.scoredItemFor(widget.assetId);
  ScannedMediaHeader? get _header =>
      _item?.header ?? c.headerFor(widget.assetId);

  bool get _isVideo {
    final kind = _header?.kind;
    return kind == ScanMediaKind.video ||
        kind == ScanMediaKind.motionPhoto ||
        kind == ScanMediaKind.livePhoto;
  }

  @override
  void initState() {
    super.initState();
    c.addListener(_onControllerChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    c.removeListener(_onControllerChanged);
    c.clearLightboxPreviewCache();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final bytes = await c.loadLightboxPreview(widget.assetId);
      if (!mounted) return;
      setState(() {
        _previewBytes = bytes;
        _loading = false;
        if (bytes == null) {
          _errorKey = 'previewUnavailable';
        }
      });
    } catch (e, stack) {
      debugPrint('AeroShrink lightbox failed: $e\n$stack');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorKey = 'previewFailed';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final header = _header;
    final selected = c.selectedIds.contains(widget.assetId);

    return Scaffold(
      backgroundColor: palette.viewerBackground,
      appBar: AppBar(
        title: Text(
          header?.displayName ?? widget.assetId,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: s.closePreview,
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _errorKey != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            s.text(_errorKey!),
                            textAlign: TextAlign.center,
                            style: TextStyle(color: palette.viewerForeground),
                          ),
                        ),
                      )
                    : _isVideo
                        ? _VideoPoster(
                            bytes: _previewBytes,
                            durationMs: header?.durationMs ?? 0,
                            durationLabel: s.lightboxDuration,
                            palette: palette,
                          )
                        : InteractiveViewer(
                            minScale: 1,
                            maxScale: 4,
                            child: Center(
                              child: _previewBytes == null
                                  ? Icon(
                                      Icons.broken_image_outlined,
                                      color: palette.viewerMuted,
                                      size: 64,
                                    )
                                  : Image.memory(
                                      _previewBytes!,
                                      fit: BoxFit.contain,
                                    ),
                            ),
                          ),
          ),
          Material(
            color: palette.sheetSurface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (header != null) _MetadataStrip(header: header, strings: s),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        OutlinedButton(
                          onPressed: () => c.toggleSelection(widget.assetId),
                          child: Text(
                            selected ? s.deselectItem : s.selectItem,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(height: 8),
                        FilledButton(
                          onPressed: header == null
                              ? null
                              : () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => BeforeAfterPreviewPage(
                                        scanner: c.scannerGateway,
                                        assetId: widget.assetId,
                                        kind: header.kind,
                                        preset: c.preset,
                                      ),
                                    ),
                                  );
                                },
                          child: Text(
                            s.compareBeforeAfter,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoPoster extends StatelessWidget {
  const _VideoPoster({
    required this.bytes,
    required this.durationMs,
    required this.durationLabel,
    required this.palette,
  });

  final Uint8List? bytes;
  final int durationMs;
  final String durationLabel;
  final AeroShrinkPalette palette;

  @override
  Widget build(BuildContext context) {
    final seconds = (durationMs / 1000).round();
    final mm = (seconds ~/ 60).toString().padLeft(2, '0');
    final ss = (seconds % 60).toString().padLeft(2, '0');
    return Stack(
      fit: StackFit.expand,
      children: [
        if (bytes != null)
          Image.memory(bytes!, fit: BoxFit.contain)
        else
          ColoredBox(color: palette.viewerScrim),
        Center(
          child: Icon(
            Icons.play_circle_fill,
            color: palette.viewerMuted,
            size: 72,
          ),
        ),
        Positioned(
          right: 16,
          bottom: 16,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.viewerScrim,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(
                '$durationLabel $mm:$ss',
                style: aeroFigures(
                  color: palette.viewerForeground,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MetadataStrip extends StatelessWidget {
  const _MetadataStrip({required this.header, required this.strings});

  final ScannedMediaHeader header;
  final AeroShrinkStrings strings;

  @override
  Widget build(BuildContext context) {
    final date = header.createdAtEpochMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(header.createdAtEpochMs)
            .toLocal()
            .toString()
            .split('.')
            .first
        : strings.lightboxUnknownDate;
    final resolution = header.width > 0 && header.height > 0
        ? '${header.width}×${header.height}'
        : '—';
    final album = (header.albumName == null || header.albumName!.isEmpty)
        ? '—'
        : header.albumName!;

    return Container(
      width: double.infinity,
      color: AeroShrinkPalette.of(context).sheetSurface,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: DefaultTextStyle(
        style: TextStyle(
          color: AeroShrinkPalette.of(context).textSecondary,
          fontSize: 13,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              header.displayName,
              style: TextStyle(
                color: AeroShrinkPalette.of(context).textPrimary,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              formatBytes(header.sizeBytes),
              style: aeroFigures(
                color: AeroShrinkPalette.of(context).textPrimary,
                fontSize: 13,
              ),
            ),
            Text('${strings.lightboxResolution}: $resolution'),
            Text('${strings.lightboxCaptured}: $date'),
            Text('${strings.lightboxAlbum}: $album'),
          ],
        ),
      ),
    );
  }
}
