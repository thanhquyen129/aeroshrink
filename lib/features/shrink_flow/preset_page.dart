import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/generated/media_scanner_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import '../bloat_radar/format_bytes.dart';
import '../monetization/freemium_gate.dart';
import 'batch_progress_page.dart';
import '../monetization/lifetime_paywall_page.dart';
import '../monetization/monetization_controller.dart';

class PresetPage extends StatefulWidget {
  const PresetPage({
    required this.controller,
    required this.monetization,
    required this.batchQueueRepository,
    super.key,
  });

  final BloatRadarController controller;
  final MonetizationController monetization;
  final BatchQueueRepository batchQueueRepository;

  @override
  State<PresetPage> createState() => _PresetPageState();
}

class _PresetPageState extends State<PresetPage> {
  bool _advancedOpen = false;
  bool _overnight = false;
  bool _busy = false;

  Future<void> _startShrink(AeroShrinkStrings s, bool unlocked) async {
    setState(() => _busy = true);
    var handedOff = false;
    final c = widget.controller;
    try {
      await c.shrinkSelected(
        overnight: unlocked && _overnight,
        onArmed: () {
          handedOff = true;
          if (!mounted) return;
          Navigator.of(context).pushReplacement(
            MaterialPageRoute<void>(
              builder: (_) => BatchProgressPage(
                controller: c,
                batchQueueRepository: widget.batchQueueRepository,
              ),
            ),
          );
        },
      );
    } on ShrinkBlocked catch (error) {
      if (handedOff || !mounted) return;
      final message = error.reason == FreemiumBlockReason.overnight
          ? s.overnightProLocked
          : s.batchLimitMessage;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
      _openPaywall();
    } on ShrinkEnqueueFailed catch (error) {
      if (handedOff || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.text(error.faultKey))),
      );
    } on StoragePreflightBlocked catch (error) {
      if (handedOff || !mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(s.lowStorageTitle),
          content: Text(
            s.lowStorageBody(
              formatBytes(error.requiredBytes),
              formatBytes(error.availableBytes),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(s.closePreview),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _openPaywall() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LifetimePaywallPage(controller: widget.monetization),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final c = widget.controller;
    final unlocked = widget.monetization.isLifetimeUnlocked;
    final palette = AeroShrinkPalette.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(s.nextPreset)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          RadioListTile<ScanPreviewPreset>(
            value: ScanPreviewPreset.maxClarity,
            groupValue: c.preset,
            onChanged: (v) => setState(() => c.setPreset(v!)),
            title: Text(s.presetMaxClarity),
          ),
          RadioListTile<ScanPreviewPreset>(
            value: ScanPreviewPreset.smartBalance,
            groupValue: c.preset,
            onChanged: (v) => setState(() => c.setPreset(v!)),
            title: Text(s.presetSmartBalance),
          ),
          RadioListTile<ScanPreviewPreset>(
            value: ScanPreviewPreset.ultraSave,
            groupValue: c.preset,
            onChanged: (v) => setState(() => c.setPreset(v!)),
            title: Text(s.presetUltraSave),
          ),
          const Divider(),
          if (!unlocked)
            ListTile(
              leading: const Icon(Icons.lock),
              title: Text(s.advancedOptions),
              subtitle: Text(s.advancedProLocked),
              onTap: _openPaywall,
            )
          else
            ExpansionTile(
              initiallyExpanded: _advancedOpen,
              onExpansionChanged: (open) =>
                  setState(() => _advancedOpen = open),
              title: Text(s.advancedOptions),
              leading: const Icon(Icons.settings),
              children: [
                ListTile(
                  title: Text(s.advancedPlaceholderTitle),
                  subtitle: Text(s.advancedPlaceholderSubtitle),
                ),
              ],
            ),
          SwitchListTile(
            value: unlocked && _overnight,
            onChanged: (v) {
              if (!unlocked) {
                _openPaywall();
                return;
              }
              setState(() => _overnight = v);
            },
            secondary: Icon(
              unlocked ? Icons.lock_open : Icons.lock,
              color: unlocked ? palette.emeraldAccent : palette.textSecondary,
            ),
            title: Text(s.overnightToggle),
            subtitle:
                Text(unlocked ? s.overnightProUnlocked : s.overnightProLocked),
          ),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed:
                  _busy ? null : () => unawaited(_startShrink(s, unlocked)),
              child: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      s.shrinkNow,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
