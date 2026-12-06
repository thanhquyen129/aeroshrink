import 'package:flutter/foundation.dart';

import '../../core/generated/billing_api.g.dart';
import '../../l10n/aeroshrink_error_mapper.dart';
import '../../l10n/aeroshrink_strings.dart';
import 'billing_gateway.dart';
import 'freemium_gate.dart';

class MonetizationController extends ChangeNotifier {
  MonetizationController({required BillingGateway gateway}) : _gateway = gateway;

  final BillingGateway _gateway;

  bool isLifetimeUnlocked = false;
  String? formattedPrice;
  bool priceFromStore = false;
  BillingPurchaseState state = BillingPurchaseState.unknown;
  BillingErrorCode errorCode = BillingErrorCode.none;
  String? _rawStatus;
  bool busy = false;

  Future<void> initialize() async {
    await refresh();
  }

  Future<void> refresh() async {
    busy = true;
    notifyListeners();
    try {
      final entitlement = await _gateway.getEntitlement();
      _apply(entitlement);
      final product = await _gateway.queryLifetimeProduct();
      if (product != null && product.formattedPrice.trim().isNotEmpty) {
        formattedPrice = product.formattedPrice;
        priceFromStore = true;
      } else {
        final refreshed = await _gateway.refreshEntitlement();
        _apply(refreshed);
        final retry = await _gateway.queryLifetimeProduct();
        if (retry != null && retry.formattedPrice.trim().isNotEmpty) {
          formattedPrice = retry.formattedPrice;
          priceFromStore = true;
        } else {
          priceFromStore = false;
        }
      }
    } catch (error) {
      _rawStatus = error.toString();
      errorCode = BillingErrorCode.unknown;
      priceFromStore = formattedPrice != null;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> purchase() async {
    await _runStoreAction(_gateway.purchaseLifetime);
  }

  Future<void> restore() async {
    await _runStoreAction(_gateway.restorePurchases);
  }

  Future<void> _runStoreAction(
    Future<EntitlementSnapshot> Function() action,
  ) async {
    busy = true;
    notifyListeners();
    try {
      final snapshot = await action();
      _apply(snapshot);
      if (snapshot.isLifetimeUnlocked) {
        isLifetimeUnlocked = true;
      }
    } catch (error) {
      _rawStatus = error.toString();
      errorCode = BillingErrorCode.unknown;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  void _apply(EntitlementSnapshot snapshot) {
    isLifetimeUnlocked = snapshot.isLifetimeUnlocked;
    state = snapshot.state;
    errorCode = snapshot.errorCode;
    _rawStatus = snapshot.errorMessage;
  }

  /// Store and engine text is mapped. The raw English sentence is never returned.
  String? localizedStatus(AeroShrinkStrings strings) {
    return AeroShrinkErrorMapper.billing(
      strings: strings,
      code: errorCode,
      state: state,
      raw: _rawStatus,
    );
  }

  String priceLine(AeroShrinkStrings strings) {
    if (priceFromStore && formattedPrice != null && formattedPrice!.isNotEmpty) {
      return formattedPrice!;
    }
    return strings.paywallPriceFallback;
  }

  static const String productId = FreemiumGate.lifetimeProductId;
}
