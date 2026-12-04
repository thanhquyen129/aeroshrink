import Foundation

/// Pure calendar evaluator for Overnight Smart Shrink scheduling windows,
/// supporting both same-day windows (e.g., `01:00..05:00`) and midnight-wrapping
/// windows (e.g., `23:00..06:00`).
enum OvernightWindowEvaluator {
    static func isWithinWindow(
        date: Date,
        config: OvernightScheduleConfig,
        calendar: Calendar = .current
    ) -> Bool {
        let startMinutes = clampedMinutes(hour: config.windowStartHour, minute: config.windowStartMinute)
        let endMinutes = clampedMinutes(hour: config.windowEndHour, minute: config.windowEndMinute)
        if startMinutes == endMinutes {
            // Equal start and end represents a full 24-hour eligible window (matches Android parity).
            return true
        }

        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let currentMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)

        if startMinutes < endMinutes {
            return currentMinutes >= startMinutes && currentMinutes < endMinutes
        } else {
            // Wraps past midnight (e.g., 23:00..06:00)
            return currentMinutes >= startMinutes || currentMinutes < endMinutes
        }
    }

    /// Returns the next strictly-future occurrence of `windowStartHour:windowStartMinute:00` after `date`.
    static func nextWindowStartDate(
        after date: Date,
        config: OvernightScheduleConfig,
        calendar: Calendar = .current
    ) -> Date {
        let startHour = Int(max(0, min(23, config.windowStartHour)))
        let startMinute = Int(max(0, min(59, config.windowStartMinute)))

        let dayComps = calendar.dateComponents([.year, .month, .day], from: date)
        var candidateComps = DateComponents()
        candidateComps.year = dayComps.year
        candidateComps.month = dayComps.month
        candidateComps.day = dayComps.day
        candidateComps.hour = startHour
        candidateComps.minute = startMinute
        candidateComps.second = 0

        if let todayStart = calendar.date(from: candidateComps), todayStart > date {
            return todayStart
        }

        if let todayStart = calendar.date(from: candidateComps),
           let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) {
            return tomorrowStart
        }

        return date.addingTimeInterval(24 * 60 * 60)
    }

    /// Returns the earliest `BGProcessingTaskRequest.earliestBeginDate`:
    /// - If `date` is already inside the active overnight window, schedules promptly (`date + 60s`).
    /// - Otherwise returns `nextWindowStartDate(after: date, config: config, calendar: calendar)`.
    static func nextEarliestBeginDate(
        from date: Date,
        config: OvernightScheduleConfig,
        calendar: Calendar = .current
    ) -> Date {
        if isWithinWindow(date: date, config: config, calendar: calendar) {
            return date.addingTimeInterval(60)
        }
        return nextWindowStartDate(after: date, config: config, calendar: calendar)
    }

    /// If `date` is inside the active overnight window, returns the exact `Date` when this window closes.
    static func currentWindowEndDate(
        from date: Date,
        config: OvernightScheduleConfig,
        calendar: Calendar = .current
    ) -> Date? {
        guard isWithinWindow(date: date, config: config, calendar: calendar) else {
            return nil
        }

        let startMinutes = clampedMinutes(hour: config.windowStartHour, minute: config.windowStartMinute)
        let endMinutes = clampedMinutes(hour: config.windowEndHour, minute: config.windowEndMinute)
        let endHour = Int(max(0, min(23, config.windowEndHour)))
        let endMinute = Int(max(0, min(59, config.windowEndMinute)))

        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let currentMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)

        var endComps = DateComponents()
        endComps.year = comps.year
        endComps.month = comps.month
        endComps.day = comps.day
        endComps.hour = endHour
        endComps.minute = endMinute
        endComps.second = 0

        guard let sameDayEnd = calendar.date(from: endComps) else {
            return nil
        }

        if startMinutes > endMinutes && currentMinutes >= startMinutes {
            return calendar.date(byAdding: .day, value: 1, to: sameDayEnd)
        }
        return sameDayEnd
    }

    private static func clampedMinutes(hour: Int64, minute: Int64) -> Int {
        let h = Int(max(0, min(23, hour)))
        let m = Int(max(0, min(59, minute)))
        return h * 60 + m
    }
}
