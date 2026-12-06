import 'package:flutter/material.dart';

import '../theme/aeroshrink_palette.dart';
import 'aeroshrink_l10n_data.g.dart';
import 'locale_controller.dart';

Future<void> showAppLanguageSheet(BuildContext context) {
  final controller = LocaleScope.of(context);
  final messenger = ScaffoldMessenger.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) {
      final height = MediaQuery.sizeOf(sheetContext).height * 0.72;
      return SafeArea(
        child: SizedBox(
          height: height,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final strings = AeroShrinkStrings.of(context);
              final selected = controller.savedOverride;
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text(
                      strings.languageTitle,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      children: [
                        ListTile(
                          title: Text(strings.languageSystemDefault),
                          subtitle: Text(strings.languageSystemSubtitle),
                          trailing: selected == kAppLocaleSystem
                              ? Icon(
                                  Icons.check,
                                  color: AeroShrinkPalette.of(context)
                                      .emeraldAccent,
                                )
                              : null,
                          onTap: () => _choose(
                            sheetContext,
                            controller,
                            messenger,
                            kAppLocaleSystem,
                          ),
                        ),
                        for (final tag in AeroShrinkL10nData.orderedTags)
                          ListTile(
                            title: Text(AeroShrinkL10nData.autonyms[tag]!),
                            trailing: selected == tag
                                ? Icon(
                                    Icons.check,
                                    color: AeroShrinkPalette.of(context)
                                        .emeraldAccent,
                                  )
                                : null,
                            onTap: () => _choose(
                              sheetContext,
                              controller,
                              messenger,
                              tag,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}

Future<void> _choose(
  BuildContext sheetContext,
  LocaleController controller,
  ScaffoldMessengerState messenger,
  String value,
) async {
  await controller.setOverride(value);
  if (!sheetContext.mounted) return;
  final notice = AeroShrinkStrings(controller.effectiveTag).languageChangedNotice;
  Navigator.of(sheetContext).pop();
  messenger.showSnackBar(SnackBar(content: Text(notice)));
}
