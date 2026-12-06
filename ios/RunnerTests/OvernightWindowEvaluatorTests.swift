import XCTest
@testable import Runner

final class OvernightWindowEvaluatorTests: XCTestCase {
    private var utcCalendar: Calendar!

    override func setUp() {
        super.setUp()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        utcCalendar = cal
    }

    private func makeDate(year: Int = 2026, month: Int = 5, day: Int = 10, hour: Int, minute: Int) -> Date {
        let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
        return utcCalendar.date(from: comps)!
    }

    private func makeConfig(startH: Int64, startM: Int64, endH: Int64, endM: Int64) -> OvernightScheduleConfig {
        return OvernightScheduleConfig(
            enabled: true,
            windowStartHour: startH,
            windowStartMinute: startM,
            windowEndHour: endH,
            windowEndMinute: endM,
            minMediaAgeMonths: 3,
            preset: .smartBalance,
            outputFormat: .autoOptimal,
            maxFilesPerNight: 200,
            minBatteryPercent: 20
        )
    }

    func testMidnightWrappingWindow2300To0600() {
        let config = makeConfig(startH: 23, startM: 0, endH: 6, endM: 0)

        XCTAssertFalse(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 22, minute: 59), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 23, minute: 0), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 23, minute: 45), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 0, minute: 0), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 3, minute: 30), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 5, minute: 59), config: config, calendar: utcCalendar))
        XCTAssertFalse(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 6, minute: 0), config: config, calendar: utcCalendar))
        XCTAssertFalse(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 14, minute: 0), config: config, calendar: utcCalendar))
    }

    func testSameDayWindow0100To0500() {
        let config = makeConfig(startH: 1, startM: 0, endH: 5, endM: 0)

        XCTAssertFalse(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 0, minute: 59), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 1, minute: 0), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 4, minute: 59), config: config, calendar: utcCalendar))
        XCTAssertFalse(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 5, minute: 0), config: config, calendar: utcCalendar))
    }

    func testNextWindowStartDateCalculation() {
        let config = makeConfig(startH: 23, startM: 0, endH: 6, endM: 0)

        // Daytime 15:00 on May 10 -> May 10 23:00
        let afternoon = makeDate(day: 10, hour: 15, minute: 0)
        let expectedSameDay = makeDate(day: 10, hour: 23, minute: 0)
        XCTAssertEqual(OvernightWindowEvaluator.nextWindowStartDate(after: afternoon, config: config, calendar: utcCalendar), expectedSameDay)
        XCTAssertEqual(OvernightWindowEvaluator.nextEarliestBeginDate(from: afternoon, config: config, calendar: utcCalendar), expectedSameDay)

        // Late night 23:30 on May 10 -> nextWindowStartDate is May 11 23:00; nextEarliestBeginDate is +60s
        let lateNight = makeDate(day: 10, hour: 23, minute: 30)
        let expectedNextDay = makeDate(day: 11, hour: 23, minute: 0)
        XCTAssertEqual(OvernightWindowEvaluator.nextWindowStartDate(after: lateNight, config: config, calendar: utcCalendar), expectedNextDay)
        XCTAssertEqual(OvernightWindowEvaluator.nextEarliestBeginDate(from: lateNight, config: config, calendar: utcCalendar), lateNight.addingTimeInterval(60))

        // Early morning 02:00 on May 11 (inside window) -> currentWindowEndDate is May 11 06:00
        let earlyMorning = makeDate(day: 11, hour: 2, minute: 0)
        XCTAssertEqual(OvernightWindowEvaluator.currentWindowEndDate(from: earlyMorning, config: config, calendar: utcCalendar), makeDate(day: 11, hour: 6, minute: 0))

        // Pre-midnight 23:15 on May 10 (inside window) -> currentWindowEndDate is May 11 06:00
        let preMidnight = makeDate(day: 10, hour: 23, minute: 15)
        XCTAssertEqual(OvernightWindowEvaluator.currentWindowEndDate(from: preMidnight, config: config, calendar: utcCalendar), makeDate(day: 11, hour: 6, minute: 0))
    }

    func testMorningSummaryNotificationFormatting() {
        let msg = OvernightBackgroundTaskManager.formatMorningSummaryBody(
            bytesSaved: 2_400_000_000,
            filesCommitted: 42
        )
        XCTAssertEqual(msg, "Overnight Shrink freed 2.4 GB across 42 file(s) — quality preserved.")

        let single = OvernightBackgroundTaskManager.formatMorningSummaryBody(
            bytesSaved: 500_000_000,
            filesCommitted: 1
        )
        XCTAssertEqual(single, "Overnight Shrink freed 0.5 GB across 1 file(s) — quality preserved.")
    }

    func testEqualStartAndEndIsFull24HourWindow() {
        let config = makeConfig(startH: 23, startM: 0, endH: 23, endM: 0)
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 12, minute: 30), config: config, calendar: utcCalendar))
        XCTAssertTrue(OvernightWindowEvaluator.isWithinWindow(date: makeDate(hour: 23, minute: 0), config: config, calendar: utcCalendar))
    }
}
