import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/generated/batch_queue_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import '../bloat_radar/format_bytes.dart';
import '../cloud_bill/cloud_savings_calculator.dart';
import '../safety_net/compression_history_page.dart';

class CompletionPage extends StatefulWidget {
  const CompletionPage({
    required this.controller,
    required this.batchQueueRepository,
    super.key,
  });

  final BloatRadarController controller;
  final BatchQueueRepository batchQueueRepository;

  @override
  State<CompletionPage> createState() => _CompletionPageState();
}

class _CompletionPageState extends State<CompletionPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  late final Animation<double> _freedAnim;
  bool _trashing = false;
  bool _acknowledged = false;

  @override
  void initState() {
    super.initState();
    final saved =
        widget.controller.activeJob?.totalBytesSaved.toDouble() ?? 0.0;
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _freedAnim = Tween<double>(begin: 0, end: saved).animate(
      CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic),
    );
    unawaited(_anim.forward());
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  void _acknowledge() {
    if (_acknowledged) return;
    _acknowledged = true;
    widget.controller.acknowledgeShrinkSession();
  }

  Future<void> _moveToTrash(AeroShrinkStrings s) async {
    setState(() => _trashing = true);
    try {
      final result = await widget.controller.trashActiveJob();
      if (!mounted) return;
      final status = result?.status;
      if (status == TrashOutcomeStatus.trashed) {
        _acknowledged = true;
        final messenger = ScaffoldMessenger.of(context);
        final navigator = Navigator.of(context);
        widget.controller.acknowledgeShrinkSession(clearSelection: true);
        unawaited(widget.controller.refreshLibrary());
        navigator.popUntil((route) => route.isFirst);
        messenger.showSnackBar(
          SnackBar(content: Text(s.trashedNotice)),
        );
        return;
      }
      if (status == TrashOutcomeStatus.requiresManualConfirmation) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.safetyStatusManualRequired)),
        );
      } else if (status == TrashOutcomeStatus.failed ||
          status == TrashOutcomeStatus.permissionDenied ||
          result == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.errGeneric)),
        );
      }
    } finally {
      if (mounted) setState(() => _trashing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final savings = widget.controller.lastSavings;
    final cloudLine = savings == null
        ? s.cloudNone
        : CloudSavingsCalculator.formatDisplayLine(
            estimate: savings,
            strings: s,
            formatVnd: _fmtVnd,
          );

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _acknowledge();
      },
      child: Scaffold(
        key: const Key('completion-page'),
        appBar: AppBar(
          title: Text(
            s.completionFreed,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          leading: IconButton(
            key: const Key('completion-close'),
            tooltip: s.close,
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back),
          ),
        ),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedBuilder(
                animation: _freedAnim,
                builder: (context, _) {
                  final palette = AeroShrinkPalette.of(context);
                  return Text(
                    '${formatBytes(_freedAnim.value.round())} ${s.completionFreed}',
                    style: aeroFigures(
                      color: palette.heroMetric,
                      fontSize: 32,
                      fontWeight: FontWeight.w800,
                    ),
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  );
                },
              ),
              const SizedBox(height: 16),
              Text(
                cloudLine,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AeroShrinkPalette.of(context).textSecondary,
                ),
              ),
              const Spacer(),
              Text(
                Theme.of(context).platform == TargetPlatform.iOS
                    ? s.trashLocationIos
                    : s.trashLocationAndroid,
                key: const Key('trash-location-hint'),
                textAlign: TextAlign.center,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AeroShrinkPalette.of(context).textSecondary,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const Key('completion-trash'),
                onPressed: _trashing ? null : () => unawaited(_moveToTrash(s)),
                child: Text(
                  s.moveToTrashCta,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => CompressionHistoryPage(
                        controller: widget.controller,
                        repository: widget.batchQueueRepository,
                      ),
                    ),
                  );
                },
                child: Text(
                  s.safetyNetTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtVnd(int value) {
    if (value >= 1000000) {
      return '${(value / 1000000).toStringAsFixed(1)}M';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(0)}K';
    }
    return '$value';
  }
}
