import 'package:flutter/material.dart';

import '../../core/generated/media_scanner_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../bloat_radar/bloat_radar_controller.dart';

class PresetPage extends StatefulWidget {
  const PresetPage({required this.controller, super.key});

  final BloatRadarController controller;

  @override
  State<PresetPage> createState() => _PresetPageState();
}

class _PresetPageState extends State<PresetPage> {
  bool _advancedOpen = false;
  bool _overnight = false;
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final c = widget.controller;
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
          ExpansionTile(
            initiallyExpanded: _advancedOpen,
            onExpansionChanged: (open) => setState(() => _advancedOpen = open),
            title: Text(s.advancedOptions),
            leading: const Icon(Icons.settings),
            children: const [
              ListTile(
                title: Text('Format / max dimension / mute / target size'),
                subtitle: Text('Mapped to BatchQueue HostApi fields at enqueue'),
              ),
            ],
          ),
          SwitchListTile(
            value: _overnight,
            onChanged: (v) => setState(() => _overnight = v),
            title: Text(s.overnightToggle),
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    try {
                      await c.shrinkSelected(overnight: _overnight);
                      if (context.mounted) {
                        Navigator.of(context).pop();
                      }
                    } finally {
                      if (mounted) setState(() => _busy = false);
                    }
                  },
            child: Text(s.shrinkNow),
          ),
        ],
      ),
    );
  }
}
