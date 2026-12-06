import 'package:flutter/material.dart';

import '../../l10n/aeroshrink_strings.dart';

enum CloudOnlyChoice { skipCloudAndShrinkLocal, showDownloadHelp }

Future<CloudOnlyChoice?> showCloudOnlySheet(BuildContext context) {
  final s = AeroShrinkStrings.of(context);
  return showModalBottomSheet<CloudOnlyChoice>(
    context: context,
    showDragHandle: true,
    builder: (context) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(s.cloudOnlyTitle, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(s.cloudOnlyBody),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(
                  CloudOnlyChoice.skipCloudAndShrinkLocal,
                ),
                child: Text(
                  s.cloudOnlySkip,
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(
                  CloudOnlyChoice.showDownloadHelp,
                ),
                child: Text(
                  s.cloudOnlyHelp,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> showCloudDownloadHelp(BuildContext context) {
  final s = AeroShrinkStrings.of(context);
  return showDialog<void>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: Text(s.cloudOnlyHelp),
        content: Text(s.cloudOnlyHelpBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(s.closePreview),
          ),
        ],
      );
    },
  );
}
