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

    func test_weekIncludesTodayWhenDaylightSavingSkipsMidnight() {
        // Chile springs forward at midnight on Sunday 2026-09-06, so that day starts at 01:00.
        // A Sunday-start week then begins at 01:00, and stepping a day at a time must still reach
        // Monday's midnight-keyed bucket.
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = TimeZone(identifier: "America/Santiago")!
        santiago.firstWeekday = 1
        let sunday = santiago.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 12))!
        let monday = santiago.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 12))!

        var tally = AcceptedWordTally()
        tally.record(2, at: sunday, calendar: santiago)
        tally.record(5, at: monday, calendar: santiago)

        XCTAssertEqual(tally.count(onDayOf: monday, calendar: santiago), 5)
        XCTAssertEqual(tally.count(inWeekOf: monday, calendar: santiago), 7)
    }

    func test_dayKeysStayGregorianWhateverTheUsersCalendar() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = calendar.timeZone
        var tally = AcceptedWordTally()
        tally.record(3, at: date(2026, 12, 9), calendar: buddhist)

        XCTAssertEqual(tally.dailyCounts, ["2026-12-09": 3], "keys must not follow the Buddhist era year")
        XCTAssertEqual(tally.count(onDayOf: date(2026, 12, 9), calendar: calendar), 3,
                       "switching calendars later still finds the same day")
    }

    func test_chineseLeapMonthDaysGetTheirOwnKeys() {
        // 2025 has a leap sixth month: 2025-06-25 is month 6 day 1, and 2025-07-25 is leap month 6
        // day 1. Their Chinese year-month-day numbers match, so the keys must not come from them.
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        var tally = AcceptedWordTally()
        tally.record(1, at: date(2025, 6, 25), calendar: chinese)
        tally.record(10, at: date(2025, 7, 25), calendar: chinese)

        XCTAssertEqual(tally.count(onDayOf: date(2025, 6, 25), calendar: chinese), 1)
        XCTAssertEqual(tally.count(onDayOf: date(2025, 7, 25), calendar: chinese), 10)
    }
}
