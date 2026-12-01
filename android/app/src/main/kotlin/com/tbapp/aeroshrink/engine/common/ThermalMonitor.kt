package com.tbapp.aeroshrink.engine.common

import android.content.Context
import android.os.Build
import android.os.PowerManager
import androidx.annotation.RequiresApi
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

interface ThermalStatusSource {
    val sdkInt: Int
    fun getCurrentThermalStatus(): Int
    fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable?
}

class AndroidThermalStatusSource(
    applicationContext: Context,
) : ThermalStatusSource {
    private val powerManager: PowerManager? =
        applicationContext.getSystemService(PowerManager::class.java)

    override val sdkInt: Int
        get() = Build.VERSION.SDK_INT

    override fun getCurrentThermalStatus(): Int {
        if (sdkInt < Build.VERSION_CODES.Q) {
            return PowerManager.THERMAL_STATUS_NONE
        }
        return Api29ThermalHelper.getCurrentThermalStatus(powerManager)
    }

    override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? {
        if (sdkInt < Build.VERSION_CODES.Q || powerManager == null) {
            return null
        }
        val executor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "aeroshrink-thermal").apply { isDaemon = true }
        }
        return Api29ThermalHelper.registerListener(powerManager, executor, onStatusChanged)
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private object Api29ThermalHelper {
        fun getCurrentThermalStatus(powerManager: PowerManager?): Int {
            return powerManager?.currentThermalStatus ?: PowerManager.THERMAL_STATUS_NONE
        }

        fun registerListener(
            powerManager: PowerManager,
            executor: ExecutorService,
            onStatusChanged: (Int) -> Unit,
        ): AutoCloseable {
            val listener = PowerManager.OnThermalStatusChangedListener { status ->
                onStatusChanged(status)
            }
            powerManager.addThermalStatusListener(executor, listener)
            return AutoCloseable {
                try {
                    powerManager.removeThermalStatusListener(listener)
                } finally {
                    executor.shutdown()
                }
            }
        }
    }
}

/**
 * Monitors device thermal status on Android API 29+ (`PowerManager.currentThermalStatus`)
 * with safe `NOMINAL` fallback on API 26-28 and deduplicated change notifications.
 */
class ThermalMonitor(
    private val source: ThermalStatusSource,
) {
    constructor(applicationContext: Context) : this(
        AndroidThermalStatusSource(applicationContext.applicationContext),
    )

    private val lock = Any()
    private var registrationHandle: AutoCloseable? = null
    private var lastEmittedLevel: DeviceThermalLevel? = null

    fun currentThermalLevel(): DeviceThermalLevel {
        if (source.sdkInt < Build.VERSION_CODES.Q) {
            return DeviceThermalLevel.NOMINAL
        }
        return mapAndroidThermalStatus(source.getCurrentThermalStatus())
    }

    fun startListening(onLevelChanged: (DeviceThermalLevel) -> Unit) {
        synchronized(lock) {
            stopListeningLocked()
            if (source.sdkInt < Build.VERSION_CODES.Q) {
                lastEmittedLevel = DeviceThermalLevel.NOMINAL
                return
            }
            lastEmittedLevel = currentThermalLevel()
            registrationHandle = source.registerListener { rawStatus ->
                val mapped = mapAndroidThermalStatus(rawStatus)
                val shouldEmit = synchronized(lock) {
                    if (registrationHandle == null || mapped == lastEmittedLevel) {
                        false
                    } else {
                        lastEmittedLevel = mapped
                        true
                    }
                }
                if (shouldEmit) {
                    onLevelChanged(mapped)
                }
            }
        }
    }

    fun stopListening() {
        synchronized(lock) {
            stopListeningLocked()
        }
    }

    private fun stopListeningLocked() {
        val handle = registrationHandle
        registrationHandle = null
        lastEmittedLevel = null
        if (handle != null) {
            try {
                handle.close()
            } catch (_: Exception) {
                // Best-effort listener cleanup during teardown.
            }
        }
    }

    companion object {
        // Mirror PowerManager.THERMAL_STATUS_* integers so JVM unit tests run without Robolectric.
        const val STATUS_NONE = 0
        const val STATUS_LIGHT = 1
        const val STATUS_MODERATE = 2
        const val STATUS_SEVERE = 3
        const val STATUS_CRITICAL = 4
        const val STATUS_EMERGENCY = 5
        const val STATUS_SHUTDOWN = 6

        fun mapAndroidThermalStatus(status: Int): DeviceThermalLevel {
            return when {
                status <= STATUS_LIGHT -> DeviceThermalLevel.NOMINAL
                status == STATUS_MODERATE -> DeviceThermalLevel.FAIR
                status == STATUS_SEVERE -> DeviceThermalLevel.SERIOUS
                else -> DeviceThermalLevel.CRITICAL
            }
        }
    }
}
