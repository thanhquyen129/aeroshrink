import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/generated/billing_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/BillingApi.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.tbapp.aeroshrink.bridge',
      includeErrorClass: false,
    ),
    swiftOut: 'ios/Runner/Bridge/BillingApi.g.swift',
    swiftOptions: SwiftOptions(
      includeErrorClass: false,
    ),
  ),
)
enum BillingPurchaseState {
  unknown,
  notOwned,
  pending,
  purchased,
  restored,
  cancelled,
  refunded,
  error,
}

enum BillingErrorCode {
  none,
  storeUnavailable,
  productNotFound,
  userCancelled,
  pending,
  networkUnavailable,
  verificationFailed,
  unknown,
}

class BillingProductInfo {
  BillingProductInfo({
    required this.productId,
    required this.title,
    required this.description,
    required this.formattedPrice,
    required this.currencyCode,
  });

  final String productId;
  final String title;
  final String description;
  final String formattedPrice;
  final String currencyCode;
}

class EntitlementSnapshot {
  EntitlementSnapshot({
    required this.isLifetimeUnlocked,
    required this.state,
    required this.isOfflineCache,
    required this.errorCode,
    this.purchaseEpochMs,
    this.lastVerifiedSource,
    this.errorMessage,
  });

  final bool isLifetimeUnlocked;
  final BillingPurchaseState state;
  final int? purchaseEpochMs;
  final String? lastVerifiedSource;
  final bool isOfflineCache;
  final BillingErrorCode errorCode;
  final String? errorMessage;
}

@HostApi()
abstract class BillingHostApi {
  EntitlementSnapshot getEntitlement();

  @async
  BillingProductInfo? queryLifetimeProduct();

  @async
  EntitlementSnapshot purchaseLifetime();

  @async
  EntitlementSnapshot restorePurchases();

  @async
  EntitlementSnapshot refreshEntitlement();
}

@FlutterApi()
abstract class BillingFlutterApi {
  void onEntitlementChanged(EntitlementSnapshot snapshot);
}
