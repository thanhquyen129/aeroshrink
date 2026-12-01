package com.tbapp.aeroshrink.engine.common

import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ThermalMonitorTest {

    @Test
    fun mapAndroidThermalStatus_mapsAllPlatformStatusesAccurately() {
        assertEquals(DeviceThermalLevel.NOMINAL, ThermalMonitor.mapAndroidThermalStatus(-1))
        assertEquals(DeviceThermalLevel.NOMINAL, ThermalMonitor.mapAndroidThermalStatus(ThermalMonitor.STATUS_NONE))
        assertEquals(DeviceThermalLevel.NOMINAL, ThermalMonitor.mapAndroidThermalStatus(ThermalMonitor.STATUS_LIGHT))
        assertEquals(DeviceThermalLevel.FAIR, ThermalMonitor.mapAndroidThermalStatus(ThermalMonitor.STATUS_MODERATE))
        assertEquals(DeviceThermalLevel.SERIOUS, ThermalMonitor.mapAndroidThermalStatus(ThermalMonitor.STATUS_SEVERE))
        assertEquals(DeviceThermalLevel.CRITICAL, ThermalMonitor.mapAndroidThermalStatus(ThermalMonitor.STATUS_CRITICAL))
        assertEquals(DeviceThermalLevel.CRITICAL, ThermalMonitor.mapAndroidThermalStatus(ThermalMonitor.STATUS_EMERGENCY))
        assertEquals(DeviceThermalLevel.CRITICAL, ThermalMonitor.mapAndroidThermalStatus(ThermalMonitor.STATUS_SHUTDOWN))
        assertEquals(DeviceThermalLevel.CRITICAL, ThermalMonitor.mapAndroidThermalStatus(99))
    }

    @Test
    fun apiBelow29_fallsBackSafelyToNominalWithoutRegisteringListener() {
        var registered = false
        val monitor = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 28
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_CRITICAL
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable {
                    registered = true
                    return AutoCloseable { }
                }
            },
        )

        assertEquals(DeviceThermalLevel.NOMINAL, monitor.currentThermalLevel())
        val emitted = mutableListOf<DeviceThermalLevel>()
        monitor.startListening { emitted.add(it) }
        assertEquals(false, registered)
        assertTrue(emitted.isEmpty())
        monitor.stopListening()
    }

    @Test
    fun listener_deduplicatesConsecutiveMappedLevelsAndUnregistersOnStop() {
        var callback: ((Int) -> Unit)? = null
        var closed = false
        val monitor = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_NONE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable {
                    callback = onStatusChanged
                    return AutoCloseable {
                        closed = true
                        callback = null
                    }
                }
            },
        )

        val emitted = mutableListOf<DeviceThermalLevel>()
        monitor.startListening { emitted.add(it) }

        // NONE -> LIGHT both map to NOMINAL: must deduplicate
        callback?.invoke(ThermalMonitor.STATUS_LIGHT)
        assertTrue(emitted.isEmpty())

        callback?.invoke(ThermalMonitor.STATUS_MODERATE)
        callback?.invoke(ThermalMonitor.STATUS_MODERATE)
        callback?.invoke(ThermalMonitor.STATUS_SEVERE)
        callback?.invoke(ThermalMonitor.STATUS_EMERGENCY)
        callback?.invoke(ThermalMonitor.STATUS_SHUTDOWN)

        assertEquals(
            listOf(
                DeviceThermalLevel.FAIR,
                DeviceThermalLevel.SERIOUS,
                DeviceThermalLevel.CRITICAL,
            ),
            emitted,
        )

        monitor.stopListening()
        assertTrue(closed)
    }
}
