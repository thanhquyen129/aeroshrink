import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/aeroshrink_strings.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import '../bloat_radar/format_bytes.dart';
import '../safety_net/safety_net_history_sheet.dart';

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

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final savings = widget.controller.lastSavings;
    final vnd = savings == null
        ? '—'
        : '${_fmtVnd(savings.annualVndLow)}–${_fmtVnd(savings.annualVndHigh)} VND';
    final usd = savings == null
        ? '—'
        : '\$${savings.annualUsdLow.toStringAsFixed(0)}–\$${savings.annualUsdHigh.toStringAsFixed(0)}';

    return Scaffold(
      appBar: AppBar(title: Text(s.completionFreed)),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimatedBuilder(
              animation: _freedAnim,
              builder: (context, _) {
                return Text(
                  '${formatBytes(_freedAnim.value.round())} ${s.completionFreed}',
                  style: Theme.of(context).textTheme.headlineMedium,
                  textAlign: TextAlign.center,
                );
              },
            ),
            const SizedBox(height: 16),
            Text(
              s.cloudSavings(vnd, usd),
              textAlign: TextAlign.center,
            ),
            const Spacer(),
            FilledButton(
              onPressed: _trashing
                  ? null
                  : () async {
                      setState(() => _trashing = true);
                      try {
                        await widget.controller.trashActiveJob();
                      } finally {
                        if (mounted) setState(() => _trashing = false);
                      }
                    },
              child: Text(s.moveToTrashCta),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => SafetyNetHistorySheet(
                    repository: widget.batchQueueRepository,
                  ),
                );
              },
              child: Text(s.safetyNetTitle),
            ),
          ],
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
