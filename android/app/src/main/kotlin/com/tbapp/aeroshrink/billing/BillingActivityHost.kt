package com.tbapp.aeroshrink.billing

import android.app.Activity
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicReference

/**
 * Holds the current billing [Activity] without leaking it past destroy.
 * Purchase calls fail immediately when the host is detached.
 */
class BillingActivityHost {
    private val ref = AtomicReference<WeakReference<Activity>?>()

    fun attach(activity: Activity) {
        ref.set(WeakReference(activity))
    }

    fun detach(activity: Activity) {
        val current = ref.get()?.get()
        if (current == null || current === activity) {
            ref.set(null)
        }
    }

    fun currentActivity(): Activity? {
        val activity = ref.get()?.get() ?: return null
        if (activity.isFinishing || activity.isDestroyed) {
            return null
        }
        return activity
    }
}
