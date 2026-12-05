import 'package:aeroshrink/core/generated/billing_api.g.dart';
import 'package:aeroshrink/features/monetization/billing_gateway.dart';
import 'package:aeroshrink/features/monetization/monetization_controller.dart';

EntitlementSnapshot lockedEntitlement() {
  return EntitlementSnapshot(
    isLifetimeUnlocked: false,
    state: BillingPurchaseState.notOwned,
    isOfflineCache: false,
    errorCode: BillingErrorCode.none,
  );
}

final class FakeBillingGateway implements BillingGateway {
  FakeBillingGateway({EntitlementSnapshot? entitlement})
      : entitlement = entitlement ?? lockedEntitlement();

  EntitlementSnapshot entitlement;
  BillingProductInfo? product;
  int purchaseCalls = 0;
  int restoreCalls = 0;
  int refreshCalls = 0;

  @override
  Future<EntitlementSnapshot> getEntitlement() async => entitlement;

  @override
  Future<BillingProductInfo?> queryLifetimeProduct() async => product;

  @override
  Future<EntitlementSnapshot> purchaseLifetime() async {
    purchaseCalls += 1;
    return entitlement;
  }

  @override
  Future<EntitlementSnapshot> restorePurchases() async {
    restoreCalls += 1;
    return entitlement;
  }

  @override
  Future<EntitlementSnapshot> refreshEntitlement() async {
    refreshCalls += 1;
    return entitlement;
  }
}

MonetizationController fakeMonetization({FakeBillingGateway? gateway}) {
  return MonetizationController(gateway: gateway ?? FakeBillingGateway());
}
