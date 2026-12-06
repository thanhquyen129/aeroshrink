import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/aeroshrink_strings.dart';
import '../../platform/system_mailbox.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import 'completion_page.dart';
import 'error_report_page.dart';

/// Full-screen batch progress. Opens the moment Shrink is armed, before the
/// native enqueue future returns, so a single small photo never looks idle.
class BatchProgressPage extends StatefulWidget {
  const BatchProgressPage({
    required this.controller,
    required this.batchQueueRepository,
    this.mailbox = const SystemMailbox(),
    super.key,
  });

  final BloatRadarController controller;
  final BatchQueueRepository batchQueueRepository;
  final Mailbox mailbox;

  @override
  State<BatchProgressPage> createState() => _BatchProgressPageState();
}

class _BatchProgressPageState extends State<BatchProgressPage> {
  bool _left = false;

  BloatRadarController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.attachBatchProgressRoute();
    c.addListener(_onController);
    if (c.phase == BloatRadarPhase.completed) {
      _left = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openCompletion());
    }
  }

  @override
  void dispose() {
    c.removeListener(_onController);
    c.detachBatchProgressRoute();
    super.dispose();
  }

  void _onController() {
    if (!mounted || _left) return;
    final phase = c.phase;
    if (phase == BloatRadarPhase.completed) {
      _left = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openCompletion());
      return;
    }
    if (phase == BloatRadarPhase.error) {
      _left = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_openError()));
      return;
    }
    if (_shouldReturnHome(phase)) {
      _left = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop();
      });
      return;
    }
    setState(() {});
  }

  bool _shouldReturnHome(BloatRadarPhase phase) {
    if (phase == BloatRadarPhase.shrinking ||
        phase == BloatRadarPhase.completed ||
        phase == BloatRadarPhase.error) {
      return false;
    }
    if (c.hasActiveShrinkFault) return false;
    return !c.hasActiveShrinkSession;
  }

  Future<void> _openError() async {
    if (!mounted) return;
    final owned = await openErrorReport(
      context: context,
      controller: c,
      repository: widget.batchQueueRepository,
      mailbox: widget.mailbox,
      replace: true,
    );
    if (!owned && mounted) {
      Navigator.of(context).pop();
    }
  }

  void _openCompletion() {
    if (!mounted) return;
    if (c.phase != BloatRadarPhase.completed) {
      _left = false;
      return;
    }
    if (!c.markCompletionPresented()) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => CompletionPage(
          controller: c,
          batchQueueRepository: widget.batchQueueRepository,
        ),
      ),
    );
  }

  void _closeFault() {
    _left = true;
    c.acknowledgeShrinkSession();
    if (mounted) Navigator.of(context).pop();
  }

  void _onUserBack() {
    if (_left) return;
    if (c.phase == BloatRadarPhase.completed) {
      _left = true;
      _openCompletion();
      return;
    }
    if (c.phase == BloatRadarPhase.error || c.hasActiveShrinkFault) {
      _closeFault();
      return;
    }
    _left = true;
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final percent = (c.batchFraction * 100).round().clamp(0, 100);
    final percentLabel = s.batchProgressPercent('$percent');
    final countLabel =
        s.batchProgressCount('${c.batchCursor}', '${c.batchTotal}');
    final fault = c.localizedError(s);
    final showFault = c.phase == BloatRadarPhase.error ||
        (c.hasActiveShrinkFault && c.phase != BloatRadarPhase.shrinking);
    final showControls = c.phase == BloatRadarPhase.shrinking && !showFault;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _onUserBack();
      },
      child: Scaffold(
        key: const Key('batch-progress-page'),
        backgroundColor: palette.scaffold,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: IconButton(
            key: const Key('batch-progress-back'),
            tooltip: s.close,
            onPressed: _onUserBack,
            icon: const Icon(Icons.arrow_back),
          ),
          title: Text(
            s.batchProgressTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(24, 24, 24, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    percentLabel,
                    key: const Key('batch-progress-percent'),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: aeroFigures(
                      color: palette.heroMetric,
                      fontSize: 42,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Semantics(
                  label: percentLabel,
                  value: countLabel,
                  child: LinearProgressIndicator(
                    key: const Key('batch-progress-bar'),
                    value: c.batchFraction.clamp(0.0, 1.0),
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(8),
                    color: palette.emeraldAccent,
                    backgroundColor: palette.chipInactive,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  countLabel,
                  key: const Key('batch-progress-count'),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (c.batchCurrentName.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    c.batchCurrentName,
                    key: const Key('batch-progress-file'),
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(color: palette.textSecondary, fontSize: 14),
                  ),
                ],
                if (c.batchThermalPaused) ...[
                  const SizedBox(height: 12),
                  Text(
                    s.errThermalPaused,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.textSecondary),
                  ),
                ],
                if (showFault && fault != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    fault,
                    textAlign: TextAlign.center,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.textPrimary),
                  ),
                ],
                const Spacer(),
                if (showControls)
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('batch-progress-pause'),
                          onPressed: c.batchCancelPending
                              ? null
                              : () => unawaited(c.pauseOrResumeActiveShrink()),
                          child: Text(
                            c.batchPaused
                                ? s.notifyActionResume
                                : s.notifyActionPause,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('batch-progress-cancel'),
                          onPressed: c.batchCancelPending
                              ? null
                              : () => unawaited(c.cancelActiveShrink()),
                          child: Text(
                            s.shareActionCancel,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ),
                if (showFault) ...[
                  const SizedBox(height: 12),
                  FilledButton(
                    key: const Key('batch-progress-close'),
                    onPressed: _closeFault,
                    child: Text(
                      s.close,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
