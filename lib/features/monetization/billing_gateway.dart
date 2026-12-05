import '../../core/generated/billing_api.g.dart';

abstract interface class BillingGateway {
  Future<EntitlementSnapshot> getEntitlement();
  Future<BillingProductInfo?> queryLifetimeProduct();
  Future<EntitlementSnapshot> purchaseLifetime();
  Future<EntitlementSnapshot> restorePurchases();
  Future<EntitlementSnapshot> refreshEntitlement();
}

final class PigeonBillingGateway implements BillingGateway {
  PigeonBillingGateway({BillingHostApi? hostApi})
      : _hostApi = hostApi ?? BillingHostApi();

  final BillingHostApi _hostApi;

  @override
  Future<EntitlementSnapshot> getEntitlement() => _hostApi.getEntitlement();

  @override
  Future<BillingProductInfo?> queryLifetimeProduct() =>
      _hostApi.queryLifetimeProduct();

  @override
  Future<EntitlementSnapshot> purchaseLifetime() => _hostApi.purchaseLifetime();

  @override
  Future<EntitlementSnapshot> restorePurchases() => _hostApi.restorePurchases();

  @override
  Future<EntitlementSnapshot> refreshEntitlement() =>
      _hostApi.refreshEntitlement();
}
