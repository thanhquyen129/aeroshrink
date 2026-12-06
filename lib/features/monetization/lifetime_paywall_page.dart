import 'package:flutter/material.dart';

import '../../l10n/aeroshrink_strings.dart';
import '../../theme/aeroshrink_palette.dart';
import '../cloud_bill/cloud_savings_calculator.dart';
import 'monetization_controller.dart';

class LifetimePaywallPage extends StatelessWidget {
  const LifetimePaywallPage({
    required this.controller,
    this.savedBytes = 0,
    super.key,
  });

  final MonetizationController controller;
  final int savedBytes;

  @override
  Widget build(BuildContext context) {
    final s = AeroShrinkStrings.of(context);
    final savings = CloudSavingsCalculator().estimate(savedBytes);
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: Text(s.paywallTitle)),
          body: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                s.paywallHeadline,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(s.paywallOnce),
              const SizedBox(height: 12),
              Text(
                CloudSavingsCalculator.formatDisplayLine(
                  estimate: savings,
                  strings: s,
                  formatVnd: (value) => value.toString(),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                controller.priceLine(s),
                style: aeroFigures(
                  color: AeroShrinkPalette.of(context).heroMetric,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (controller.localizedStatus(s) != null) ...[
                const SizedBox(height: 8),
                Text(controller.localizedStatus(s)!),
              ],
              const SizedBox(height: 16),
              Text(s.paywallFreeKeeps),
              const SizedBox(height: 8),
              Text(s.paywallProGets),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: controller.busy || controller.isLifetimeUnlocked
                    ? null
                    : () => controller.purchase(),
                child: Text(
                  controller.isLifetimeUnlocked
                      ? s.lifetimeOwned
                      : s.paywallBuy,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: controller.busy ? null : () => controller.restore(),
                child: Text(
                  s.restorePurchases,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
