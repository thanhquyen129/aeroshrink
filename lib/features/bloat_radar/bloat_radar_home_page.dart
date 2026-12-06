import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/generated/media_scanner_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../l10n/language_picker_sheet.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../monetization/freemium_gate.dart';
import '../monetization/lifetime_paywall_page.dart';
import '../monetization/monetization_controller.dart';
import '../preview/quick_lightbox_page.dart';
import '../safety_net/safety_net_history_sheet.dart';
import '../shrink_flow/completion_page.dart';
import '../shrink_flow/preset_page.dart';
import 'bloat_radar_controller.dart';
import 'bloat_score.dart';
import 'bloat_sort.dart';
import 'cloud_only_sheet.dart';
import 'format_bytes.dart';

class BloatRadarHomePage extends StatefulWidget {
  const BloatRadarHomePage({
    required this.controller,
    required this.batchQueueRepository,
    required this.monetization,
    super.key,
  });

  final BloatRadarController controller;
  final BatchQueueRepository batchQueueRepository;
  final MonetizationController monetization;

  @override
  State<BloatRadarHomePage> createState() => _BloatRadarHomePageState();
}

class _BloatRadarHomePageState extends State<BloatRadarHomePage> {
  bool _selectMode = false;
  String? _dragAnchorId;

  BloatRadarController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChanged);
    widget.monetization.addListener(_onChanged);
  }

  @override
  void dispose() {
    c.removeListener(_onChanged);
    widget.monetization.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (c.phase == BloatRadarPhase.completed && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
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
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(s.appTitle),
        actions: [
          IconButton(
            tooltip: s.languageTooltip,
            onPressed: () => showAppLanguageSheet(context),
            icon: const Icon(Icons.language),
          ),
          IconButton(
            tooltip: widget.monetization.isLifetimeUnlocked
                ? s.lifetimeOwned
                : s.paywallTitle,
            onPressed: _openPaywall,
            icon: Icon(
              widget.monetization.isLifetimeUnlocked
                  ? Icons.verified
                  : Icons.lock_open,
            ),
          ),
          IconButton(
            tooltip: s.safetyNetTitle,
            onPressed: () {
              showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => SafetyNetHistorySheet(
                  repository: widget.batchQueueRepository,
                ),
              );
            },
            icon: const Icon(Icons.history),
          ),
        ],
      ),
      body: _buildBody(s),
      bottomNavigationBar: c.selectedCount > 0
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton(
                  onPressed: () async {
                    await _openPreset(context);
                  },
                  child: Text(
                    '${s.nextPreset} · ${c.selectedCount} ${s.selectedCount}',
                  ),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildBody(AeroShrinkStrings s) {
    switch (c.phase) {
      case BloatRadarPhase.checkingPermission:
      case BloatRadarPhase.scanning:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(s.scanning),
              if (c.phase == BloatRadarPhase.scanning)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: LinearProgressIndicator(value: c.scanProgress),
                ),
            ],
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
        return _readyBody(s);
      case BloatRadarPhase.error:
        return Center(child: Text(c.localizedError(s) ?? s.errGeneric));
    }
  }

  Widget _readyBody(AeroShrinkStrings s) {
    final items = c.visibleItems;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (c.accessLevel == LibraryAccessLevel.limited)
          MaterialBanner(
            content: Text(s.limitedAccessBody),
            actions: [
              TextButton(
                onPressed: () => unawaited(c.openLimitedPicker()),
                child: Text(s.manageSelectedPhotos),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(
            s.libraryUses(
              formatBytes(c.headline.totalBytes),
              formatBytes(c.headline.estimatedReclaimableBytes),
            ),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: BloatBucketId.values.map((bucket) {
                    final selected = c.activeBucket == bucket;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(_bucketLabel(s, bucket)),
                        selected: selected,
                        onSelected: (_) => c.selectBucket(bucket),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ),
            ),
            PopupMenuButton<BloatSortMode>(
              tooltip: s.sortTooltip,
              initialValue: c.sortMode,
              onSelected: c.setSortMode,
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: BloatSortMode.mostBloated,
                  child: Text(s.sortMostBloated),
                ),
                PopupMenuItem(
                  value: BloatSortMode.sizeLargeToSmall,
                  child: Text(s.sortSizeLargeToSmall),
                ),
                PopupMenuItem(
                  value: BloatSortMode.sizeSmallToLarge,
                  child: Text(s.sortSizeSmallToLarge),
                ),
                PopupMenuItem(
                  value: BloatSortMode.dateOldestFirst,
                  child: Text(s.sortDateOldestFirst),
                ),
                PopupMenuItem(
                  value: BloatSortMode.dateNewestFirst,
                  child: Text(s.sortDateNewestFirst),
                ),
              ],
              icon: const Icon(Icons.sort),
            ),
            const SizedBox(width: 4),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              TextButton(
                onPressed: () {
                  final result = c.selectAllOver50MbInActiveBucket();
                  if (result == BulkSelectionResult.lifetimeRequired) {
                    _openPaywall();
                  }
                },
                child: Text(s.selectAllOver50Mb),
              ),
              TextButton(
                onPressed: () {
                  setState(() => _selectMode = !_selectMode);
                },
                child: Text(_selectMode ? s.selectDone : s.selectMode),
              ),
              if (c.selectedCount > 0)
                TextButton(
                  onPressed: c.clearSelection,
                  child: Text(s.selectClear),
                ),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? Center(child: Text(s.emptyLibrary))
              : NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    _prefetchVisible(items);
                    return false;
                  },
                  child: GridView.builder(
                    padding: const EdgeInsets.all(8),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final selected = c.selectedIds.contains(item.assetId);
                      final bytes = c.thumbnailBytes(item.assetId);
                      return GestureDetector(
                        onLongPress: () {
                          setState(() {
                            _selectMode = true;
                            _dragAnchorId = item.assetId;
                          });
                          c.toggleSelection(item.assetId);
                        },
                        onPanUpdate: _selectMode
                            ? (_) {
                                if (_dragAnchorId != null) {
                                  c.selectRange([item.assetId], selected: true);
                                }
                              }
                            : null,
                        onTap: () => c.toggleSelection(item.assetId),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              child: bytes == null
                                  ? const Icon(Icons.image_outlined)
                                  : Image.memory(bytes, fit: BoxFit.cover),
                            ),
                            Align(
                              alignment: Alignment.topLeft,
                              child: IconButton(
                                tooltip: s.quickPreviewTooltip,
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                onPressed: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => QuickLightboxPage(
                                        controller: c,
                                        assetId: item.assetId,
                                      ),
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Icons.zoom_in,
                                  color: Colors.white,
                                  size: 20,
                                  shadows: [
                                    Shadow(
                                      blurRadius: 4,
                                      color: Colors.black87,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (item.header.isCloudOnly)
                              const Align(
                                alignment: Alignment.topCenter,
                                child: _CloudBadge(),
                              ),
                            if (selected)
                              const Align(
                                alignment: Alignment.topRight,
                                child: Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(
                                    Icons.check_circle,
                                    color: Colors.lightGreenAccent,
                                  ),
                                ),
                              ),
                            Align(
                              alignment: Alignment.bottomLeft,
                              child: Container(
                                width: double.infinity,
                                color: Colors.black54,
                                padding: const EdgeInsets.all(4),
                                child: Text(
                                  formatBytes(item.sizeBytes),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  void _prefetchVisible(List<ScoredMediaItem> items) {
    final ids = items.take(60).map((e) => e.assetId).toList(growable: false);
    unawaited(c.ensureThumbnails(ids));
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

  void _openPaywall() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LifetimePaywallPage(controller: widget.monetization),
      ),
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
        ),
      ),
    );
  }
}

class _CloudBadge extends StatelessWidget {
  const _CloudBadge();

  @override
  Widget build(BuildContext context) {
    final label = AeroShrinkStrings.of(context).onCloudBadge;
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      color: Colors.black87,
      child: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 10),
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text(body, textAlign: TextAlign.center),
            const SizedBox(height: 20),
            FilledButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }
}
