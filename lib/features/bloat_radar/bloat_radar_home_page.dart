import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/generated/media_scanner_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../l10n/language_picker_sheet.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../monetization/freemium_gate.dart';
import '../monetization/lifetime_paywall_page.dart';
import '../monetization/monetization_controller.dart';
import '../preview/quick_lightbox_page.dart';
import '../safety_net/compression_history.dart';
import '../safety_net/compression_history_page.dart';
import '../../platform/system_mailbox.dart';
import '../../theme/aeroshrink_theme_controller.dart';
import '../shrink_flow/batch_progress_page.dart';
import '../shrink_flow/completion_page.dart';
import '../shrink_flow/error_report_page.dart';
import '../shrink_flow/preset_page.dart';
import 'bloat_radar_controller.dart';
import 'bloat_score.dart';
import 'bloat_sort.dart';
import 'cloud_only_sheet.dart';
import 'radar_view_store.dart';
import 'column_select_range.dart';
import 'format_bytes.dart';

class BloatRadarHomePage extends StatefulWidget {
  const BloatRadarHomePage({
    required this.controller,
    required this.batchQueueRepository,
    required this.monetization,
    this.viewStore = const MethodChannelRadarViewStore(),
    super.key,
  });

  final BloatRadarController controller;
  final BatchQueueRepository batchQueueRepository;
  final MonetizationController monetization;
  final RadarViewStore viewStore;

  @override
  State<BloatRadarHomePage> createState() => _BloatRadarHomePageState();
}

class _BloatRadarHomePageState extends State<BloatRadarHomePage>
    with WidgetsBindingObserver {
  bool _selectMode = false;
  int? _anchorIndex;
  int? _lastRangeEnd;
  bool _completionPushScheduled = false;
  bool _errorPushScheduled = false;
  final Mailbox _mailbox = const SystemMailbox();

  BloatRadarController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChanged);
    widget.batchQueueRepository.addListener(_onChanged);
    widget.monetization.addListener(_onChanged);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreViewMode());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(c.reattachActiveShrink());
      unawaited(widget.batchQueueRepository.refreshJobsAndHistory());
    }
  }

  Future<void> _restoreViewMode() async {
    final saved = await widget.viewStore.read();
    if (!mounted) return;
    c.setViewMode(saved);
  }

  void _toggleView() {
    final next = c.viewMode == RadarViewMode.list
        ? RadarViewMode.thumb
        : RadarViewMode.list;
    c.setViewMode(next);
    unawaited(widget.viewStore.write(next));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_onChanged);
    widget.batchQueueRepository.removeListener(_onChanged);
    widget.monetization.removeListener(_onChanged);
    super.dispose();
  }

  void _openBatchProgress() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BatchProgressPage(
          controller: c,
          batchQueueRepository: widget.batchQueueRepository,
        ),
      ),
    );
  }

  void _openHistory() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CompressionHistoryPage(
          controller: c,
          repository: widget.batchQueueRepository,
        ),
      ),
    );
  }

  void _onItemTap(String assetId) {
    if (c.isSelectionLocked(assetId)) {
      _openBatchProgress();
      return;
    }
    c.toggleSelection(assetId);
  }

  String? _activityLabel(AeroShrinkStrings strings, String assetId) {
    return activityLabelFor(c, strings, assetId);
  }

  void _onChanged() {
    _presentCompletionIfHomeIsVisible();
    _presentErrorIfHomeIsVisible();
    if (mounted) setState(() {});
  }

  void _presentErrorIfHomeIsVisible() {
    if (!mounted) return;
    if (c.phase != BloatRadarPhase.error || c.scanRetryArmed) return;
    if (c.isBatchProgressVisible) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (_errorPushScheduled) return;
    _errorPushScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _errorPushScheduled = false;
      if (!mounted) return;
      if (c.phase != BloatRadarPhase.error || c.scanRetryArmed) return;
      if (c.isBatchProgressVisible) return;
      final current = ModalRoute.of(context);
      if (current != null && !current.isCurrent) return;
      unawaited(
        openErrorReport(
          context: context,
          controller: c,
          repository: widget.batchQueueRepository,
          mailbox: _mailbox,
          replace: false,
        ),
      );
    });
  }

  /// Completion is a one-shot route. Bucket, sort, and list/grid rebuilds
  /// must not push it again after the user has seen or dismissed it.
  void _presentCompletionIfHomeIsVisible() {
    if (!mounted) return;
    if (c.phase != BloatRadarPhase.completed) return;
    if (c.isBatchProgressVisible) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (_completionPushScheduled) return;
    _completionPushScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _completionPushScheduled = false;
      if (!mounted) return;
      if (c.phase != BloatRadarPhase.completed) return;
      if (c.isBatchProgressVisible) return;
      final current = ModalRoute.of(context);
      if (current != null && !current.isCurrent) return;
      if (!c.markCompletionPresented()) return;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CompletionPage(
            controller: c,
            batchQueueRepository: widget.batchQueueRepository,
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final theme = AeroShrinkThemeScope.maybeOf(context);
    return Scaffold(
      backgroundColor: palette.scaffold,
      appBar: _HomeBar(
        palette: palette,
        strings: s,
        lifetimeUnlocked: widget.monetization.isLifetimeUnlocked,
        onLanguage: () => showAppLanguageSheet(context),
        themeTooltip: theme == null ? null : s.text(theme.tooltipKey),
        themeIcon: theme?.toggleIcon,
        onTheme: theme == null
            ? null
            : () {
                final key = theme.toggle();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(s.text(key))),
                );
              },
        onPaywall: _openPaywall,
        pendingCleanupCount: pendingOriginalCleanupCount(
          jobs: widget.batchQueueRepository.jobs,
          records: widget.batchQueueRepository.safetyNetHistory,
        ),
        onHistory: _openHistory,
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: palette.paintsScaffoldGlow
              ? LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    palette.scaffoldGlow,
                    palette.scaffold,
                  ],
                  stops: const <double>[0, 0.28],
                )
              : null,
          color: palette.paintsScaffoldGlow ? null : palette.scaffold,
        ),
        child: _buildBody(s, palette),
      ),
      bottomNavigationBar: c.selectedCount > 0
          ? DecoratedBox(
              decoration: BoxDecoration(
                color: palette.scaffold,
                border: Border(top: BorderSide(color: palette.cardBorder)),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: FilledButton(
                    onPressed: () async {
                      await _openPreset(context);
                    },
                    child: Text(
                      '${s.nextPreset} · ${c.selectedCount} ${s.selectedCount}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                    ),
                  ),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildBody(AeroShrinkStrings s, AeroShrinkPalette palette) {
    switch (c.phase) {
      case BloatRadarPhase.checkingPermission:
      case BloatRadarPhase.scanning:
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  s.scanning,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: palette.textPrimary),
                ),
                if (c.phase == BloatRadarPhase.scanning)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: LinearProgressIndicator(value: c.scanProgress),
                  ),
              ],
            ),
          ),
        );
      case BloatRadarPhase.needPermission:
        return _PermissionPane(
          title: s.permissionDeniedTitle,
          body: s.permissionDeniedBody,
          actionLabel: s.grantAccess,
          onAction: () => unawaited(c.requestAccess()),
        );
      case BloatRadarPhase.limitedAccess:
      case BloatRadarPhase.ready:
      case BloatRadarPhase.shrinking:
      case BloatRadarPhase.completed:
        return _readyBody(s, palette);
      case BloatRadarPhase.error:
        if (c.scanRetryArmed) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    s.errScanFailed,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: palette.textPrimary, fontSize: 16),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('scan-retry'),
                    onPressed: () => unawaited(c.retryLibraryScan()),
                    child: Text(s.errScanRetry),
                  ),
                ],
              ),
            ),
          );
        }
        return const SizedBox.shrink();
    }
  }

  Widget _readyBody(AeroShrinkStrings s, AeroShrinkPalette palette) {
    final items = c.visibleItems;
    final header = _HomeHeader(
      strings: s,
      palette: palette,
      controller: c,
      selectMode: _selectMode,
      onToggleSelectMode: () {
        setState(() => _selectMode = !_selectMode);
      },
      onSelectHeavy: () {
        final result = c.selectAllOver50MbInActiveBucket();
        if (result == BulkSelectionResult.lifetimeRequired) {
          _openPaywall();
        }
      },
      onSort: () => _openSortSheet(s, palette),
      onToggleView: _toggleView,
      onOpenProgress: _openBatchProgress,
      pendingCleanupCount: pendingOriginalCleanupCount(
        jobs: widget.batchQueueRepository.jobs,
        records: widget.batchQueueRepository.safetyNetHistory,
      ),
      onPendingCleanup: _openHistory,
    );
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        _prefetchVisible(items);
        return false;
      },
      child: CustomScrollView(
        key: Key(
          c.viewMode == RadarViewMode.thumb
              ? 'radar-media-grid'
              : 'radar-media-list',
        ),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            sliver: SliverToBoxAdapter(child: header),
          ),
          if (items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
                child: Text(
                  s.emptyLibrary,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: palette.textSecondary),
                ),
              ),
            )
          else if (c.viewMode == RadarViewMode.thumb)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
              sliver: _ThumbSliver(
                items: items,
                controller: c,
                strings: s,
                palette: palette,
                onToggle: _onItemTap,
                onLongPressStart: (index) {
                  if (c.isSelectionLocked(items[index].assetId)) return;
                  _selectMode = true;
                  _anchorIndex = index;
                  _lastRangeEnd = null;
                  c.toggleSelection(items[index].assetId);
                  setState(() {});
                },
                onLongPressMove: (global) => _extendColumnRange(global, items),
                onPreview: (assetId) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => QuickLightboxPage(
                        controller: c,
                        assetId: assetId,
                      ),
                    ),
                  );
                },
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
              sliver: SliverList.separated(
                itemCount: items.length,
                separatorBuilder: (context, index) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final item = items[index];
                  return _MediaCard(
                    item: item,
                    index: index,
                    selected: c.selectedIds.contains(item.assetId),
                    bytes: c.thumbnailBytes(item.assetId),
                    strings: s,
                    palette: palette,
                    compressingLabel: _activityLabel(s, item.assetId),
                    onToggle: () => _onItemTap(item.assetId),
                    onLongPressStart: () {
                      if (c.isSelectionLocked(item.assetId)) return;
                      _selectMode = true;
                      _anchorIndex = index;
                      _lastRangeEnd = null;
                      c.toggleSelection(item.assetId);
                      setState(() {});
                    },
                    onLongPressMove: (global) =>
                        _extendColumnRange(global, items),
                    onPreview: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => QuickLightboxPage(
                            controller: c,
                            assetId: item.assetId,
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  /// Long-press drag selects a contiguous index span (list column or grid
  /// row-major order). A normal vertical drag never enters this path.
  void _extendColumnRange(Offset global, List<ScoredMediaItem> items) {
    final anchor = _anchorIndex;
    if (anchor == null) return;
    final current = _indexAt(global);
    if (current == null || current == _lastRangeEnd) return;
    _lastRangeEnd = current;
    c.selectRange(
      assetIdsInColumnRange(
        itemCount: items.length,
        anchorIndex: anchor,
        currentIndex: current,
        idAt: (index) => items[index].assetId,
      ),
      selected: true,
    );
  }

  int? _indexAt(Offset global) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      global,
      View.of(context).viewId,
    );
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is int) {
        return target.metaData as int;
      }
    }
    return null;
  }

  void _prefetchVisible(List<ScoredMediaItem> items) {
    final ids = items.take(60).map((e) => e.assetId).toList(growable: false);
    unawaited(c.ensureThumbnails(ids));
  }

  void _openPaywall() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LifetimePaywallPage(controller: widget.monetization),
      ),
    );
  }

  Future<void> _openSortSheet(
    AeroShrinkStrings s,
    AeroShrinkPalette palette,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  s.sortTooltip,
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              ),
              for (final mode in BloatSortMode.values)
                ListTile(
                  title: Text(
                    _sortLabel(s, mode),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: c.sortMode == mode
                      ? Icon(Icons.check, color: palette.emeraldAccent)
                      : null,
                  onTap: () {
                    c.setSortMode(mode);
                    Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openPreset(BuildContext context) async {
    if (c.selectionContainsCloudOnly) {
      final choice = await showCloudOnlySheet(context);
      if (!context.mounted || choice == null) return;
      if (choice == CloudOnlyChoice.showDownloadHelp) {
        await showCloudDownloadHelp(context);
        return;
      }
      c.removeCloudOnlyFromSelection();
      if (c.selectedCount == 0) return;
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PresetPage(
          controller: c,
          monetization: widget.monetization,
          batchQueueRepository: widget.batchQueueRepository,
        ),
      ),
    );
  }
}

String _sortLabel(AeroShrinkStrings s, BloatSortMode mode) {
  return switch (mode) {
    BloatSortMode.mostBloated => s.sortMostBloated,
    BloatSortMode.sizeLargeToSmall => s.sortSizeLargeToSmall,
    BloatSortMode.sizeSmallToLarge => s.sortSizeSmallToLarge,
    BloatSortMode.dateOldestFirst => s.sortDateOldestFirst,
    BloatSortMode.dateNewestFirst => s.sortDateNewestFirst,
  };
}

String _bucketLabel(AeroShrinkStrings s, BloatBucketId id) {
  return switch (id) {
    BloatBucketId.mostBloated => s.bucketMostBloated,
    BloatBucketId.heavyVideosOver100Mb => s.bucketHeavyVideos,
    BloatBucketId.rawOr48Mp => s.bucketRaw48,
    BloatBucketId.motionOrLive => s.bucketMotionLive,
    BloatBucketId.screenshots => s.bucketScreenshots,
    BloatBucketId.olderThanSixMonths => s.bucketOlder,
  };
}

String? activityLabelFor(
  BloatRadarController controller,
  AeroShrinkStrings strings,
  String assetId,
) {
  switch (controller.batchLockFor(assetId)) {
    case GalleryBatchLock.running:
      final percent = controller.compressingPercentFor(assetId) ?? 0;
      return strings.itemCompressingProgress('$percent');
    case GalleryBatchLock.queued:
      return strings.itemQueuedProgress;
    case GalleryBatchLock.none:
      return null;
  }
}

class _PendingCleanupLine extends StatelessWidget {
  const _PendingCleanupLine({
    required this.palette,
    required this.label,
    required this.onTap,
  });

  final AeroShrinkPalette palette;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: palette.chipInactive,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: const Key('pending-originals-banner'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 10, 8),
          child: Text(
            label,
            key: const Key('pending-originals-banner-text'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: palette.emeraldAccent,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

String _clock(int durationMs) {
  final seconds = (durationMs / 1000).round();
  final minutes = seconds ~/ 60;
  final remain = (seconds % 60).toString().padLeft(2, '0');
  return '$minutes:$remain';
}

String _metaLine(ScannedMediaHeader header, AeroShrinkStrings s) {
  final parts = <String>[];
  if (header.width > 0 && header.height > 0) {
    parts.add('${header.width}×${header.height}');
  }
  if (header.durationMs > 0) {
    parts.add(_clock(header.durationMs));
  }
  switch (header.kind) {
    case ScanMediaKind.motionPhoto:
    case ScanMediaKind.livePhoto:
      parts.add(s.bucketMotionLive);
    case ScanMediaKind.screenshot:
      parts.add(s.bucketScreenshots);
    case ScanMediaKind.rawStill:
      parts.add(s.bucketRaw48);
    case ScanMediaKind.image:
    case ScanMediaKind.video:
    case ScanMediaKind.unknown:
      break;
  }
  return parts.join(' · ');
}

double _stripHeight(BuildContext context) {
  final scaled = MediaQuery.textScalerOf(context).scale(14);
  return math.max(36, scaled + 28);
}

class _HomeBar extends StatelessWidget implements PreferredSizeWidget {
  const _HomeBar({
    required this.palette,
    required this.strings,
    required this.lifetimeUnlocked,
    required this.onLanguage,
    required this.onPaywall,
    required this.onHistory,
    required this.pendingCleanupCount,
    this.themeTooltip,
    this.themeIcon,
    this.onTheme,
  });

  final AeroShrinkPalette palette;
  final AeroShrinkStrings strings;
  final bool lifetimeUnlocked;
  final VoidCallback onLanguage;
  final VoidCallback onPaywall;
  final VoidCallback onHistory;
  final int pendingCleanupCount;
  final String? themeTooltip;
  final IconData? themeIcon;
  final VoidCallback? onTheme;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: palette.scaffold,
      child: SizedBox(
        height: kToolbarHeight,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
          child: Row(
            children: [
              Flexible(
                child: Text(
                  strings.appTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _OfflinePill(palette: palette, label: strings.paywallOnce),
              if (onTheme != null && themeIcon != null && themeTooltip != null)
                _BarIcon(
                  buttonKey: const Key('theme-toggle'),
                  tooltip: themeTooltip!,
                  icon: themeIcon!,
                  color: palette.textPrimary,
                  onPressed: onTheme!,
                ),
              _BarIcon(
                tooltip: strings.languageTooltip,
                icon: Icons.language,
                color: palette.textPrimary,
                onPressed: onLanguage,
              ),
              _BarIcon(
                tooltip: lifetimeUnlocked
                    ? strings.lifetimeOwned
                    : strings.paywallTitle,
                icon: lifetimeUnlocked ? Icons.verified : Icons.lock_open,
                color: palette.textPrimary,
                onPressed: onPaywall,
              ),
              _BarIcon(
                buttonKey: const Key('history-button'),
                tooltip: strings.safetyNetTitle,
                icon: Icons.history,
                color: palette.textPrimary,
                onPressed: onHistory,
                badgeColor: pendingCleanupCount > 0 ? palette.emeraldAccent : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BarIcon extends StatelessWidget {
  const _BarIcon({
    super.key,
    this.buttonKey,
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
    this.badgeColor,
  });

  final Key? buttonKey;
  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;
  final Color? badgeColor;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        key: buttonKey,
        onTap: onPressed,
        radius: 18,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Center(child: Icon(icon, size: 20, color: color)),
              if (badgeColor != null)
                PositionedDirectional(
                  top: 4,
                  end: 4,
                  child: SizedBox(
                    key: const Key('history-pending-badge'),
                    width: 8,
                    height: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: badgeColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OfflinePill extends StatelessWidget {
  const _OfflinePill({required this.palette, required this.label});

  final AeroShrinkPalette palette;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      child: Tooltip(
        message: label,
        child: ExcludeSemantics(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.offlineBackground,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: palette.offlineBorder),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Icon(
                Icons.wifi_off_rounded,
                size: 14,
                color: palette.offlineForeground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeHeader extends StatelessWidget {
  const _HomeHeader({
    required this.strings,
    required this.palette,
    required this.controller,
    required this.selectMode,
    required this.onToggleSelectMode,
    required this.onSelectHeavy,
    required this.onSort,
    required this.onToggleView,
    required this.onOpenProgress,
    required this.pendingCleanupCount,
    required this.onPendingCleanup,
  });

  final AeroShrinkStrings strings;
  final AeroShrinkPalette palette;
  final BloatRadarController controller;
  final bool selectMode;
  final VoidCallback onToggleSelectMode;
  final VoidCallback onSelectHeavy;
  final VoidCallback onSort;
  final VoidCallback onToggleView;
  final VoidCallback onOpenProgress;
  final int pendingCleanupCount;
  final VoidCallback onPendingCleanup;

  @override
  Widget build(BuildContext context) {
    final s = strings;
    final reclaim = formatBytes(controller.headline.estimatedReclaimableBytes);
    final total = formatBytes(controller.headline.totalBytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (controller.accessLevel == LibraryAccessLevel.limited)
          MaterialBanner(
            content: Text(s.limitedAccessBody),
            actions: [
              TextButton(
                onPressed: () => unawaited(controller.openLimitedPicker()),
                child: Text(
                  s.manageSelectedPhotos,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        _HeroCard(
          palette: palette,
          overline: s.homeHeadlineFallback,
          metric: '~$reclaim',
          detail: s.libraryUses(total, reclaim),
          progress: controller.showsLibraryProgress
              ? _LibraryProgress(
                  controller: controller,
                  strings: s,
                  palette: palette,
                  onOpen: onOpenProgress,
                )
              : null,
          reminder: !controller.showsLibraryProgress && pendingCleanupCount > 0
              ? _PendingCleanupLine(
                  palette: palette,
                  label: s.historyPendingLine('$pendingCleanupCount'),
                  onTap: onPendingCleanup,
                )
              : null,
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _BucketStrip(strings: s, controller: controller)),
            _BarIcon(
              key: const Key('radar-view-toggle'),
              tooltip: controller.viewMode == RadarViewMode.list
                  ? s.viewAsGrid
                  : s.viewAsList,
              icon: controller.viewMode == RadarViewMode.list
                  ? Icons.grid_view_rounded
                  : Icons.view_list_rounded,
              color: palette.textPrimary,
              onPressed: onToggleView,
            ),
            _BarIcon(
              tooltip: s.sortTooltip,
              icon: Icons.sort,
              color: palette.textPrimary,
              onPressed: onSort,
            ),
          ],
        ),
        const SizedBox(height: 4),
        _ActionStrip(
          children: [
            TextButton(
              onPressed: onSelectHeavy,
              style: _actionStyle(palette),
              child: Text(
                s.selectAllOver50Mb,
                maxLines: 1,
                softWrap: false,
              ),
            ),
            TextButton(
              onPressed: onToggleSelectMode,
              style: _actionStyle(palette),
              child: Text(
                selectMode ? s.selectDone : s.selectMode,
                maxLines: 1,
                softWrap: false,
              ),
            ),
            if (controller.selectedCount > 0)
              TextButton(
                onPressed: controller.clearSelection,
                style: _actionStyle(palette),
                child: Text(
                  s.selectClear,
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

ButtonStyle _actionStyle(AeroShrinkPalette palette) {
  return TextButton.styleFrom(
    foregroundColor: palette.emeraldAccent,
    minimumSize: Size.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
  );
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.palette,
    required this.overline,
    required this.metric,
    required this.detail,
    this.progress,
    this.reminder,
  });

  final AeroShrinkPalette palette;
  final String overline;
  final String metric;
  final String detail;
  final Widget? progress;
  final Widget? reminder;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[palette.heroGradientStart, palette.heroGradientEnd],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: palette.heroBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              overline.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.heroOverline,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                metric,
                maxLines: 1,
                style: aeroFigures(
                  color: palette.heroMetric,
                  fontSize: 36,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              detail,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: palette.textSecondary, fontSize: 13),
            ),
            if (progress != null) ...[
              const SizedBox(height: 10),
              progress!,
            ],
            if (reminder != null) ...[
              const SizedBox(height: 8),
              reminder!,
            ],
          ],
        ),
      ),
    );
  }
}

class _LibraryProgress extends StatelessWidget {
  const _LibraryProgress({
    required this.controller,
    required this.strings,
    required this.palette,
    required this.onOpen,
  });

  final BloatRadarController controller;
  final AeroShrinkStrings strings;
  final AeroShrinkPalette palette;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final percent = (controller.batchFraction * 100).round().clamp(0, 100);
    final title = controller.batchThermalPaused
        ? strings.libraryProgressThermal
        : strings.libraryProgressRunning;
    final summary =
        '${strings.batchProgressCount('${controller.batchCursor}', '${controller.batchTotal}')} · ${strings.batchProgressPercent('$percent')}';
    return Material(
      color: palette.chipInactive,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: const Key('library-progress'),
        borderRadius: BorderRadius.circular(12),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.emeraldAccent,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: controller.batchFraction.clamp(0.0, 1.0),
                minHeight: 6,
                borderRadius: BorderRadius.circular(6),
                color: palette.emeraldAccent,
                backgroundColor: palette.card,
              ),
              const SizedBox(height: 6),
              Text(
                summary,
                key: const Key('library-progress-summary'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: aeroFigures(
                  color: palette.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BucketStrip extends StatelessWidget {
  const _BucketStrip({required this.strings, required this.controller});

  final AeroShrinkStrings strings;
  final BloatRadarController controller;

  @override
  Widget build(BuildContext context) {
    final palette = AeroShrinkPalette.of(context);
    final height = _stripHeight(context);
    const buckets = BloatBucketId.values;
    return SizedBox(
      height: height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        itemCount: buckets.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final bucket = buckets[index];
          final selected = controller.activeBucket == bucket;
          return Align(
            alignment: Alignment.center,
            child: _FilterChip(
              label: _bucketLabel(strings, bucket),
              selected: selected,
              palette: palette,
              onTap: () => controller.selectBucket(bucket),
            ),
          );
        },
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final AeroShrinkPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? palette.chipActive : palette.chipInactive,
      shape: StadiumBorder(
        side: BorderSide(
          color: selected ? palette.chipActive : palette.chipInactiveBorder,
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color:
                  selected ? palette.chipActiveText : palette.chipInactiveText,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionStrip extends StatelessWidget {
  const _ActionStrip({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: _stripHeight(context),
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: children,
      ),
    );
  }
}

class _MediaCard extends StatelessWidget {
  const _MediaCard({
    required this.item,
    required this.index,
    required this.selected,
    required this.bytes,
    required this.strings,
    required this.palette,
    required this.compressingLabel,
    required this.onToggle,
    required this.onLongPressStart,
    required this.onLongPressMove,
    required this.onPreview,
  });

  final ScoredMediaItem item;
  final int index;
  final bool selected;
  final Uint8List? bytes;
  final AeroShrinkStrings strings;
  final AeroShrinkPalette palette;
  final String? compressingLabel;
  final VoidCallback onToggle;
  final VoidCallback onLongPressStart;
  final ValueChanged<Offset> onLongPressMove;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context) {
    final header = item.header;
    final heavy = item.sizeBytes >= BloatScoreCalculator.selectAllMinBytes;
    final meta = _metaLine(header, strings);
    final videoLike = header.kind == ScanMediaKind.video ||
        header.kind == ScanMediaKind.motionPhoto ||
        header.kind == ScanMediaKind.livePhoto;
    final locked = compressingLabel != null;
    return MetaData(
      metaData: index,
      child: GestureDetector(
        onTap: onToggle,
        onLongPressStart: locked ? null : (_) => onLongPressStart(),
        onLongPressMoveUpdate: locked
            ? null
            : (details) => onLongPressMove(details.globalPosition),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected ? palette.cardSelected : palette.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? palette.cardSelectedBorder : palette.cardBorder,
              width: selected ? palette.cardSelectedBorderWidth : 1,
            ),
            boxShadow: palette.cardShadow.alpha == 0
                ? null
                : <BoxShadow>[
                    BoxShadow(
                      color: palette.cardShadow,
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ],
          ),
            child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Opacity(
                  opacity: locked ? 0.6 : 1,
                  child: _Thumb(
                    palette: palette,
                    bytes: bytes,
                    showPlay: videoLike,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Opacity(
                        opacity: locked ? 0.6 : 1,
                        child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              header.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Tooltip(
                            message: strings.quickPreviewTooltip,
                            child: InkResponse(
                              onTap: onPreview,
                              radius: 16,
                              child: SizedBox(
                                width: 32,
                                height: 32,
                                child: Icon(
                                  Icons.zoom_in,
                                  size: 18,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                        ),
                      ),
                      if (meta.isNotEmpty)
                        Opacity(
                          opacity: locked ? 0.6 : 1,
                          child: Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                        ),
                      Row(
                        children: [
                          Flexible(
                            child: Opacity(
                              opacity: locked ? 0.6 : 1,
                              child: Text(
                              formatBytes(item.sizeBytes),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: aeroFigures(
                                color: heavy
                                    ? palette.bloatText
                                    : palette.textPrimary,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            ),
                          ),
                          if (compressingLabel != null) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                compressingLabel!,
                                key: ValueKey<String>(
                                  'item-compressing-${item.assetId}',
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.emeraldAccent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (header.isCloudOnly)
                        Text(
                          strings.onCloudBadge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _BloatPill(
                      palette: palette,
                      score: item.bloatScore,
                      semanticsLabel: strings.sortMostBloated,
                    ),
                    const SizedBox(height: 8),
                    Opacity(
                      opacity: locked ? 0.6 : 1,
                      child: _SelectMark(
                        palette: palette,
                        selected: selected && !locked,
                        enabled: !locked,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({
    required this.palette,
    required this.bytes,
    required this.showPlay,
  });

  final AeroShrinkPalette palette;
  final Uint8List? bytes;
  final bool showPlay;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 60,
        height: 60,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: palette.chipInactive,
              child: bytes == null
                  ? Icon(Icons.image_outlined, color: palette.textSecondary)
                  : Image.memory(
                      bytes!,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
            ),
            if (showPlay)
              Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.viewerScrim,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.play_arrow_rounded,
                    size: 26,
                    color: palette.viewerForeground,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BloatPill extends StatelessWidget {
  const _BloatPill({
    required this.palette,
    required this.score,
    required this.semanticsLabel,
    this.dense = false,
  });

  final AeroShrinkPalette palette;
  final double score;
  final String semanticsLabel;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.bloatBadgeBackground,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.bloatBadgeBorder),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: dense ? 4 : 8,
              vertical: dense ? 0 : 3,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.local_fire_department_rounded,
                  size: dense ? 11 : 12,
                  color: palette.bloatBadgeText,
                ),
                const SizedBox(width: 2),
                Text(
                  score.round().toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  strutStyle: dense
                      ? const StrutStyle(
                          fontSize: 11,
                          height: 1,
                          forceStrutHeight: true,
                        )
                      : null,
                  style: aeroFigures(
                    color: palette.bloatBadgeText,
                    fontSize: dense ? 11 : 12,
                    height: dense ? 1 : null,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectMark extends StatelessWidget {
  const _SelectMark({
    required this.palette,
    required this.selected,
    this.enabled = true,
  });

  final AeroShrinkPalette palette;
  final bool selected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      enabled: enabled,
      button: enabled,
      child: SizedBox(
        width: 24,
        height: 24,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: !enabled
                ? palette.chipInactive
                : selected
                    ? palette.chipActive
                    : palette.card,
            border: Border.all(
            color: !enabled
                ? palette.cardBorder
                : selected
                      ? palette.chipActive
                      : palette.cardBorder,
              width: 1.4,
            ),
          ),
          child: selected && enabled
              ? Icon(Icons.check, size: 16, color: palette.chipActiveText)
              : null,
        ),
      ),
    );
  }
}

class _PermissionPane extends StatelessWidget {
  const _PermissionPane({
    required this.title,
    required this.body,
    required this.actionLabel,
    required this.onAction,
  });

  final String title;
  final String body;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final palette = AeroShrinkPalette.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(color: palette.textSecondary),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: onAction,
              child: Text(
                actionLabel,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

double _thumbFooterExtent(BuildContext context,
    {bool includeProgress = false}) {
  final line = MediaQuery.textScalerOf(context).scale(12);
  final progress = includeProgress ? (line * 2) + 4 : 0;
  return 8 + line + 4 + line + 8 + progress;
}

class _ThumbSliver extends StatelessWidget {
  const _ThumbSliver({
    required this.items,
    required this.controller,
    required this.strings,
    required this.palette,
    required this.onToggle,
    required this.onLongPressStart,
    required this.onLongPressMove,
    required this.onPreview,
  });

  final List<ScoredMediaItem> items;
  final BloatRadarController controller;
  final AeroShrinkStrings strings;
  final AeroShrinkPalette palette;
  final ValueChanged<String> onToggle;
  final ValueChanged<int> onLongPressStart;
  final ValueChanged<Offset> onLongPressMove;
  final ValueChanged<String> onPreview;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        const crossAxisCount = 3;
        const spacing = 8.0;
        final tileWidth =
            (constraints.crossAxisExtent - spacing * (crossAxisCount - 1)) /
                crossAxisCount;
        final includeProgress = items.any(
          (item) => controller.isSelectionLocked(item.assetId),
        );
        final footer = _thumbFooterExtent(
          context,
          includeProgress: includeProgress,
        );
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: spacing,
            crossAxisSpacing: spacing,
            mainAxisExtent: tileWidth + footer,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final item = items[index];
              return _ThumbTile(
                key: ValueKey<String>('radar-thumb-${item.assetId}'),
                item: item,
                index: index,
                footerExtent: footer,
                selected: controller.selectedIds.contains(item.assetId),
                bytes: controller.thumbnailBytes(item.assetId),
                strings: strings,
                palette: palette,
                compressingLabel:
                    activityLabelFor(controller, strings, item.assetId),
                onToggle: () => onToggle(item.assetId),
                onLongPressStart: () => onLongPressStart(index),
                onLongPressMove: onLongPressMove,
                onPreview: () => onPreview(item.assetId),
              );
            },
            childCount: items.length,
          ),
        );
      },
    );
  }
}

class _ThumbTile extends StatelessWidget {
  const _ThumbTile({
    super.key,
    required this.item,
    required this.index,
    required this.footerExtent,
    required this.selected,
    required this.bytes,
    required this.strings,
    required this.palette,
    required this.compressingLabel,
    required this.onToggle,
    required this.onLongPressStart,
    required this.onLongPressMove,
    required this.onPreview,
  });

  final ScoredMediaItem item;
  final int index;
  final double footerExtent;
  final bool selected;
  final Uint8List? bytes;
  final AeroShrinkStrings strings;
  final AeroShrinkPalette palette;
  final String? compressingLabel;
  final VoidCallback onToggle;
  final VoidCallback onLongPressStart;
  final ValueChanged<Offset> onLongPressMove;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context) {
    final header = item.header;
    final videoLike = header.kind == ScanMediaKind.video ||
        header.kind == ScanMediaKind.motionPhoto ||
        header.kind == ScanMediaKind.livePhoto;
    final locked = compressingLabel != null;
    const strut = StrutStyle(fontSize: 12, height: 1, forceStrutHeight: true);
    final nameStyle = TextStyle(
      color: palette.textPrimary,
      fontSize: 12,
      height: 1,
      fontWeight: FontWeight.w600,
    );
    return MetaData(
      metaData: index,
      child: GestureDetector(
        onTap: onToggle,
        onLongPressStart: locked ? null : (_) => onLongPressStart(),
        onLongPressMoveUpdate: locked
            ? null
            : (details) => onLongPressMove(details.globalPosition),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected ? palette.cardSelected : palette.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? palette.cardSelectedBorder : palette.cardBorder,
              width: selected ? palette.cardSelectedBorderWidth : 1,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: Opacity(
                  opacity: locked ? 0.6 : 1,
                  child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(11),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color: palette.chipInactive,
                        child: bytes == null
                            ? Icon(
                                Icons.image_outlined,
                                color: palette.textSecondary,
                              )
                            : Image.memory(
                                bytes!,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                              ),
                      ),
                      if (videoLike)
                        Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: palette.viewerScrim,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 22,
                              color: palette.viewerForeground,
                            ),
                          ),
                        ),
                      PositionedDirectional(
                        top: 4,
                        end: 4,
                        child: _SelectMark(
                          palette: palette,
                          selected: selected && !locked,
                          enabled: !locked,
                        ),
                      ),
                      PositionedDirectional(
                        bottom: 2,
                        start: 2,
                        child: Tooltip(
                          message: strings.quickPreviewTooltip,
                          child: Material(
                            color: palette.viewerScrim,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: onPreview,
                              child: SizedBox(
                                width: 28,
                                height: 28,
                                child: Icon(
                                  Icons.zoom_in,
                                  size: 16,
                                  color: palette.viewerForeground,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  ),
                ),
              ),
              SizedBox(
                height: footerExtent,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(6, 4, 6, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Opacity(
                        opacity: locked ? 0.6 : 1,
                        child: Text(
                        header.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        strutStyle: strut,
                        style: nameStyle,
                      ),
                      ),
                      const SizedBox(height: 4),
                      Opacity(
                        opacity: locked ? 0.6 : 1,
                        child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              formatBytes(item.sizeBytes),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              strutStyle: strut,
                              style: aeroFigures(
                                color: palette.textPrimary,
                                fontSize: 12,
                                height: 1,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          _BloatPill(
                            palette: palette,
                            score: item.bloatScore,
                            semanticsLabel: strings.sortMostBloated,
                            dense: true,
                          ),
                        ],
                        ),
                      ),
                      if (compressingLabel != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: palette.viewerScrim,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 1,
                              ),
                              child: Text(
                                compressingLabel!,
                                key: ValueKey<String>(
                                  'item-compressing-${item.assetId}',
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.emeraldAccent,
                                  fontSize: 11,
                                  height: 1,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
