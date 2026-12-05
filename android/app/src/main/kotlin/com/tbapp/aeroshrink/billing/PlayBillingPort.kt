package com.tbapp.aeroshrink.billing

import android.app.Activity
import android.content.Context
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Google Play Billing Client 7.x adapter.
 * One-time products are enabled via [PendingPurchasesParams].
 * Store failures map to [StoreEvent.Unavailable] so the coordinator keeps the Pro cache.
 */
class PlayBillingPort(
    context: Context,
) : StoreBillingPort {
    private val appContext = context.applicationContext
    private val pendingPurchaseCallback =
        AtomicReference<((BillingResult, List<Purchase>?) -> Unit)?>(null)
    private val cachedProduct = AtomicReference<ProductDetails?>(null)

    private val client: BillingClient = BillingClient.newBuilder(appContext)
        .enablePendingPurchases(
            PendingPurchasesParams.newBuilder()
                .enableOneTimeProducts()
                .build(),
        )
        .setListener { billingResult, purchases ->
            val callback = pendingPurchaseCallback.getAndSet(null)
            callback?.invoke(billingResult, purchases)
        }
        .build()

    override fun queryProduct(): StoreProduct? {
        if (!connect()) return null
        val latch = CountDownLatch(1)
        val holder = AtomicReference<StoreProduct?>(null)
        val product = QueryProductDetailsParams.Product.newBuilder()
            .setProductId(LifetimeEntitlementPolicy.PRODUCT_ID)
            .setProductType(BillingClient.ProductType.INAPP)
            .build()
        val params = QueryProductDetailsParams.newBuilder()
            .setProductList(listOf(product))
            .build()
        client.queryProductDetailsAsync(params) { billingResult, productDetailsList ->
            if (billingResult.responseCode == BillingClient.BillingResponseCode.OK) {
                val details = productDetailsList.firstOrNull {
                    it.productId == LifetimeEntitlementPolicy.PRODUCT_ID
                }
                if (details != null) {
                    cachedProduct.set(details)
                    val offer = details.oneTimePurchaseOfferDetails
                    holder.set(
                        StoreProduct(
                            productId = details.productId,
                            title = details.title,
                            description = details.description,
                            formattedPrice = offer?.formattedPrice ?: "",
                            currencyCode = offer?.priceCurrencyCode ?: "",
                        ),
                    )
                }
            }
            latch.countDown()
        }
        latch.await(QUERY_TIMEOUT_SECONDS, TimeUnit.SECONDS)
        return holder.get()
    }

    override fun queryOwnership(): StoreEvent {
        if (!connect()) return StoreEvent.Unavailable
        val latch = CountDownLatch(1)
        val holder = AtomicReference<StoreEvent>(StoreEvent.Unavailable)
        val params = QueryPurchasesParams.newBuilder()
            .setProductType(BillingClient.ProductType.INAPP)
            .build()
        client.queryPurchasesAsync(params) { billingResult, purchases ->
            holder.set(mapQuery(billingResult, purchases))
            latch.countDown()
        }
        if (!latch.await(QUERY_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
            return StoreEvent.Unavailable
        }
        return holder.get()
    }

    override fun launchPurchase(activity: Activity): StoreEvent {
        if (activity.isFinishing || activity.isDestroyed) {
            return StoreEvent.Unavailable
        }
        if (!connect()) return StoreEvent.Unavailable
        val details = cachedProduct.get() ?: run {
            queryProduct()
            cachedProduct.get()
        } ?: return StoreEvent.ProductNotFound

        val flow = BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(
                listOf(
                    BillingFlowParams.ProductDetailsParams.newBuilder()
                        .setProductDetails(details)
                        .build(),
                ),
            )
            .build()

        val latch = CountDownLatch(1)
        val holder = AtomicReference<StoreEvent>(StoreEvent.Unavailable)
        pendingPurchaseCallback.set { billingResult, purchases ->
            holder.set(mapPurchaseUpdate(billingResult, purchases))
            latch.countDown()
        }
        val launch = client.launchBillingFlow(activity, flow)
        if (launch.responseCode != BillingClient.BillingResponseCode.OK) {
            pendingPurchaseCallback.set(null)
            return mapResponseCode(launch.responseCode, emptyList())
        }
        if (!latch.await(PURCHASE_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
            pendingPurchaseCallback.set(null)
            return StoreEvent.Unavailable
        }
        return holder.get()
    }

    override fun acknowledge(purchaseToken: String): AckOutcome {
        if (!connect()) return AckOutcome.UNAVAILABLE
        val latch = CountDownLatch(1)
        val holder = AtomicReference(AckOutcome.UNAVAILABLE)
        val params = AcknowledgePurchaseParams.newBuilder()
            .setPurchaseToken(purchaseToken)
            .build()
        client.acknowledgePurchase(params) { billingResult ->
            holder.set(
                when (billingResult.responseCode) {
                    BillingClient.BillingResponseCode.OK -> AckOutcome.SUCCESS
                    BillingClient.BillingResponseCode.SERVICE_UNAVAILABLE,
                    BillingClient.BillingResponseCode.SERVICE_DISCONNECTED,
                    BillingClient.BillingResponseCode.SERVICE_TIMEOUT,
                    BillingClient.BillingResponseCode.NETWORK_ERROR,
                    BillingClient.BillingResponseCode.BILLING_UNAVAILABLE,
                    BillingClient.BillingResponseCode.ERROR,
                    -> AckOutcome.UNAVAILABLE
                    else -> AckOutcome.FAILED
                },
            )
            latch.countDown()
        }
        if (!latch.await(QUERY_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
            return AckOutcome.UNAVAILABLE
        }
        return holder.get()
    }

    fun endConnection() {
        pendingPurchaseCallback.set(null)
        runCatching { client.endConnection() }
    }

    private fun connect(): Boolean {
        if (client.isReady) return true
        val latch = CountDownLatch(1)
        val ok = AtomicReference(false)
        client.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(billingResult: BillingResult) {
                ok.set(billingResult.responseCode == BillingClient.BillingResponseCode.OK)
                latch.countDown()
            }

            override fun onBillingServiceDisconnected() {
                ok.set(false)
            }
        })
        if (!latch.await(QUERY_TIMEOUT_SECONDS, TimeUnit.SECONDS)) return false
        return ok.get() && client.isReady
    }

    private fun mapQuery(result: BillingResult, purchases: List<Purchase>): StoreEvent {
        if (!isOk(result.responseCode)) {
            return mapResponseCode(result.responseCode, purchases)
        }
        return mapOwnedList(purchases) ?: StoreEvent.NotOwned
    }

    private fun mapPurchaseUpdate(result: BillingResult, purchases: List<Purchase>?): StoreEvent {
        if (result.responseCode == BillingClient.BillingResponseCode.USER_CANCELED) {
            return StoreEvent.UserCancelled
        }
        if (result.responseCode == BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED) {
            return queryOwnership()
        }
        if (!isOk(result.responseCode)) {
            return mapResponseCode(result.responseCode, purchases.orEmpty())
        }
        return mapOwnedList(purchases.orEmpty()) ?: StoreEvent.NotOwned
    }

    private fun mapOwnedList(purchases: List<Purchase>): StoreEvent? {
        val match = purchases.firstOrNull { purchase ->
            purchase.products.contains(LifetimeEntitlementPolicy.PRODUCT_ID)
        } ?: return null
        return when (match.purchaseState) {
            Purchase.PurchaseState.PENDING -> StoreEvent.Pending(match.purchaseToken)
            Purchase.PurchaseState.PURCHASED -> {
                if (match.isAcknowledged) {
                    StoreEvent.OwnedAcknowledged(match.purchaseToken, match.purchaseTime)
                } else {
                    StoreEvent.OwnedNeedsAck(match.purchaseToken, match.purchaseTime)
                }
            }
            else -> StoreEvent.Unavailable
        }
    }

    private fun mapResponseCode(code: Int, purchases: List<Purchase>): StoreEvent {
        return when (code) {
            BillingClient.BillingResponseCode.USER_CANCELED -> StoreEvent.UserCancelled
            BillingClient.BillingResponseCode.ITEM_UNAVAILABLE -> StoreEvent.ProductNotFound
            BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED ->
                mapOwnedList(purchases) ?: StoreEvent.Unavailable
            else -> StoreEvent.Unavailable
        }
    }

    private fun isOk(code: Int): Boolean = code == BillingClient.BillingResponseCode.OK

    companion object {
        private const val QUERY_TIMEOUT_SECONDS = 20L
        private const val PURCHASE_TIMEOUT_SECONDS = 180L
    }
}
