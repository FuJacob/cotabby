import XCTest
@testable import Cotabby

/// Pins the per-day word tally behind the menu bar's Today and This Week counts: day keys follow
/// the calendar's own time zone, weeks start on the calendar's first weekday, and old days are
/// pruned so the stored dictionary stays small.
final class AcceptedWordTallyTests: XCTestCase {
    /// A fixed Gregorian calendar in UTC with weeks starting Monday, so the tests never depend on the
    /// machine's locale or time zone.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func test_recordAddsToTheDayItHappenedOn() {
        var tally = AcceptedWordTally()
        tally.record(3, at: date(2026, 12, 9, hour: 0), calendar: calendar)
        tally.record(4, at: date(2026, 12, 9, hour: 23), calendar: calendar)
        tally.record(5, at: date(2026, 12, 10, hour: 0), calendar: calendar)

        XCTAssertEqual(tally.count(onDayOf: date(2026, 12, 9), calendar: calendar), 7)
        XCTAssertEqual(tally.count(onDayOf: date(2026, 12, 10), calendar: calendar), 5)
        XCTAssertEqual(tally.count(onDayOf: date(2026, 12, 11), calendar: calendar), 0)
        XCTAssertEqual(tally.dailyCounts, ["2026-12-09": 7, "2026-12-10": 5])
    }

    func test_nonPositiveWordCountsAreIgnored() {
        var tally = AcceptedWordTally()
        tally.record(0, at: date(2026, 12, 9), calendar: calendar)
        tally.record(-4, at: date(2026, 12, 9), calendar: calendar)
        XCTAssertTrue(tally.dailyCounts.isEmpty)
    }

    func test_weekCountsFromTheCalendarsFirstWeekdayThroughToday() {
        // 2026-12-07 is a Monday; 2026-12-06 is the Sunday before it.
        var tally = AcceptedWordTally()
        tally.record(100, at: date(2026, 12, 6), calendar: calendar)
        tally.record(1, at: date(2026, 12, 7), calendar: calendar)
        tally.record(2, at: date(2026, 12, 9), calendar: calendar)
        tally.record(4, at: date(2026, 12, 10), calendar: calendar)

        XCTAssertEqual(tally.count(inWeekOf: date(2026, 12, 9), calendar: calendar), 3,
                       "Monday-start week excludes the Sunday before and days after today")
        XCTAssertEqual(tally.count(inWeekOf: date(2026, 12, 13), calendar: calendar), 7)

        var sundayFirst = calendar
        sundayFirst.firstWeekday = 1
        XCTAssertEqual(tally.count(inWeekOf: date(2026, 12, 9), calendar: sundayFirst), 103,
                       "a Sunday-start locale counts that Sunday")
    }

    func test_oldDaysArePrunedOnceTheWindowIsFull() {
        var tally = AcceptedWordTally()
        let start = date(2026, 11, 1)
        for offset in 0..<30 {
            tally.record(1, at: calendar.date(byAdding: .day, value: offset, to: start)!, calendar: calendar)
        }

        XCTAssertLessThanOrEqual(tally.dailyCounts.count, AcceptedWordTally.retainedDayCount)
        // 2026-11-29 is a Sunday, the last day of a Monday-start week, so its week is seven full days.
        let latest = calendar.date(byAdding: .day, value: 28, to: start)!
        XCTAssertEqual(tally.count(inWeekOf: latest, calendar: calendar), 7,
                       "pruning never drops a day of the current week")
    }

    func test_initDropsEmptyDays() {
        let tally = AcceptedWordTally(dailyCounts: ["2026-12-09": 0, "2026-12-10": 2])
        XCTAssertEqual(tally.dailyCounts, ["2026-12-10": 2])
    }
}
