package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.bridge.OvernightScheduleConfig
import java.time.Instant
import java.time.LocalTime
import android.content.Context
import com.tbapp.aeroshrink.R
import com.tbapp.aeroshrink.locale.AppLocaleContextWrapper
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.Locale

/**
 * Pure deterministic evaluator for Overnight Smart Shrink scheduling windows,
 * supporting midnight-wrapping intervals (e.g. `23:00 -> 06:00`) and same-day intervals
 * (e.g. `01:00 -> 05:00`).
 */
object OvernightWindowEvaluator {

    fun isWithinWindow(
        nowEpochMs: Long,
        config: OvernightScheduleConfig,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): Boolean {
        val now = Instant.ofEpochMilli(nowEpochMs).atZone(zoneId)
        val currentMinutes = now.hour * 60 + now.minute
        val startMinutes = normalizedMinutes(config.windowStartHour, config.windowStartMinute)
        val endMinutes = normalizedMinutes(config.windowEndHour, config.windowEndMinute)

        if (startMinutes == endMinutes) {
            // Degenerate 24-hour window: always eligible.
            return true
        }
        return if (startMinutes < endMinutes) {
            // Same-day window (e.g. 01:00 -> 05:00)
            currentMinutes in startMinutes until endMinutes
        } else {
            // Midnight-wrapping window (e.g. 23:00 -> 06:00)
            currentMinutes >= startMinutes || currentMinutes < endMinutes
        }
    }

    /**
     * Computes the delay in milliseconds until the next eligible start of the overnight window.
     *
     * @param skipCurrentWindow When `true` (e.g. rescheduling after tonight's overnight run finished),
     * always schedules for the *next* occurrence of `windowStartHour:windowStartMinute` in the future.
     * When `false` and `nowEpochMs` is already inside the active window, returns `0L`.
     */
    fun computeNextWindowStartDelayMs(
        nowEpochMs: Long,
        config: OvernightScheduleConfig,
        zoneId: ZoneId = ZoneId.systemDefault(),
        skipCurrentWindow: Boolean = false,
    ): Long {
        if (!skipCurrentWindow && isWithinWindow(nowEpochMs, config, zoneId)) {
            return 0L
        }

        val now = Instant.ofEpochMilli(nowEpochMs).atZone(zoneId)
        val startHour = config.windowStartHour.toInt().coerceIn(0, 23)
        val startMinute = config.windowStartMinute.toInt().coerceIn(0, 59)
        val targetTime = LocalTime.of(startHour, startMinute)

        var nextStart: ZonedDateTime = now.toLocalDate().atTime(targetTime).atZone(zoneId)
        if (!nextStart.isAfter(now)) {
            nextStart = now.toLocalDate().plusDays(1).atTime(targetTime).atZone(zoneId)
        }

        return (nextStart.toInstant().toEpochMilli() - nowEpochMs).coerceAtLeast(0L)
    }

    /**
     * Computes the epoch-ms cutoff timestamp for media older than `minMediaAgeMonths`.
     */
    fun computeMinAgeCutoffEpochMs(
        nowEpochMs: Long,
        minMediaAgeMonths: Long,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): Long {
        val months = minMediaAgeMonths.coerceAtLeast(0L)
        if (months == 0L) return nowEpochMs
        val now = Instant.ofEpochMilli(nowEpochMs).atZone(zoneId)
        return now.minusMonths(months).toInstant().toEpochMilli()
    }

    /**
     * Formats the morning notification summary string.
     */
    fun formatMorningSummary(
        context: Context,
        bytesSaved: Long,
        filesCommitted: Int,
    ): String {
        val safeBytes = bytesSaved.coerceAtLeast(0L)
        val gb = safeBytes.toDouble() / 1_000_000_000.0
        val formattedGb = String.format(Locale.US, "%.1f", gb)
        return AppLocaleContextWrapper.wrap(context).getString(
            R.string.notify_morning_body,
            formattedGb,
            filesCommitted,
        )
    }

    private fun normalizedMinutes(hour: Long, minute: Long): Int {
        val clampedHour = hour.toInt().coerceIn(0, 23)
        val clampedMinute = minute.toInt().coerceIn(0, 59)
        return clampedHour * 60 + clampedMinute
    }
}
