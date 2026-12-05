package com.tbapp.aeroshrink.billing

import android.content.Context
import com.tbapp.aeroshrink.bridge.BillingHostApi
import com.tbapp.aeroshrink.bridge.BillingProductInfo
import com.tbapp.aeroshrink.bridge.EntitlementSnapshot
import java.util.concurrent.Executors

class BillingBridge(
    context: Context,
    val activityHost: BillingActivityHost,
    private val port: StoreBillingPort = PlayBillingPort(context.applicationContext),
    store: EntitlementStore = EntitlementStore.open(context.applicationContext),
) : BillingHostApi {
    private val coordinator = LifetimeEntitlementCoordinator(
        store = store,
        port = port,
        activityHost = activityHost,
    )
    private val executor = Executors.newSingleThreadExecutor()

    override fun getEntitlement(): EntitlementSnapshot = coordinator.cachedSnapshot()

    override fun queryLifetimeProduct(callback: (Result<BillingProductInfo?>) -> Unit) {
        executor.execute {
            callback(runCatching { coordinator.queryProduct() })
        }
    }

    override fun purchaseLifetime(callback: (Result<EntitlementSnapshot>) -> Unit) {
        executor.execute {
            callback(runCatching { coordinator.purchase() })
        }
    }

    override fun restorePurchases(callback: (Result<EntitlementSnapshot>) -> Unit) {
        executor.execute {
            callback(runCatching { coordinator.restore() })
        }
    }

    override fun refreshEntitlement(callback: (Result<EntitlementSnapshot>) -> Unit) {
        executor.execute {
            callback(runCatching { coordinator.refresh(restoring = false) })
        }
    }

    fun dispose() {
        executor.shutdownNow()
        if (port is PlayBillingPort) {
            port.endConnection()
        }
    }
}
