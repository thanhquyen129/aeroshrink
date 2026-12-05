import 'package:flutter/foundation.dart';

import '../../core/generated/billing_api.g.dart';
import 'billing_gateway.dart';
import 'freemium_gate.dart';

class MonetizationController extends ChangeNotifier {
  MonetizationController({required BillingGateway gateway}) : _gateway = gateway;

  final BillingGateway _gateway;

  bool isLifetimeUnlocked = false;
  String? formattedPrice;
  bool priceFromStore = false;
  BillingPurchaseState state = BillingPurchaseState.unknown;
  String? statusMessage;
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
      statusMessage = error.toString();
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
      statusMessage = error.toString();
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  void _apply(EntitlementSnapshot snapshot) {
    isLifetimeUnlocked = snapshot.isLifetimeUnlocked;
    state = snapshot.state;
    statusMessage = snapshot.errorMessage;
  }

  String priceLine({required bool isVi}) {
    if (priceFromStore && formattedPrice != null && formattedPrice!.isNotEmpty) {
      return formattedPrice!;
    }
    return isVi
        ? 'Giá hiện khi cửa hàng trực tuyến — mua một lần, dùng mãi.'
        : 'Price appears when the store is online — pay once, own forever.';
  }

  static const String productId = FreemiumGate.lifetimeProductId;
}
