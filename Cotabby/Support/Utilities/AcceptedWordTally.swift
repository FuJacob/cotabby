import Foundation

/// File overview:
/// Pure bookkeeping for the menu bar word count. The all-time total has always been one integer in
/// UserDefaults; showing "today" or "this week" also needs to know *when* words were accepted, so
/// this value keeps a small per-day ledger next to that total.
///
/// It is a value type with no I/O so the calendar arithmetic (day keys, the locale's first weekday,
/// pruning) is unit-testable with a fixed `Calendar` and fixed dates. `SuggestionCoordinator` owns
/// the live copy, records into it on every accepted chunk, and persists `dailyCounts` as a
/// `[String: Int]` dictionary.
struct AcceptedWordTally: Equatable {
    /// How many days of history to keep. A week needs at most seven; the margin absorbs time-zone
    /// changes and a locale whose week starts on a different day than when the words were counted.
    static let retainedDayCount = 14

    /// Words accepted per local calendar day, keyed `yyyy-MM-dd`.
    private(set) var dailyCounts: [String: Int]

    init(dailyCounts: [String: Int] = [:]) {
        self.dailyCounts = dailyCounts.filter { $0.value > 0 }
    }

    /// Adds `words` to the day containing `date`, then drops days older than the retention window
    /// so the stored dictionary stays a few entries long forever.
    mutating func record(_ words: Int, at date: Date, calendar: Calendar = .current) {
        guard words > 0 else { return }
        let key = Self.dayKey(for: date, calendar: calendar)
        dailyCounts[key, default: 0] += words
        prune(relativeTo: date, calendar: calendar)
    }

    /// Words accepted on the day containing `date`.
    func count(onDayOf date: Date, calendar: Calendar = .current) -> Int {
        dailyCounts[Self.dayKey(for: date, calendar: calendar)] ?? 0
    }

    /// Words accepted from the start of the calendar week containing `date` through that day.
    /// The week starts on the locale's first weekday (Sunday in the US, Monday in most of Europe),
    /// matching how Calendar and the menu bar clock present weeks to the user.
    func count(inWeekOf date: Date, calendar: Calendar = .current) -> Int {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else {
            return count(onDayOf: date, calendar: calendar)
        }
        var total = 0
        var day = week.start
        let today = calendar.startOfDay(for: date)
        while day <= today {
            total += dailyCounts[Self.dayKey(for: day, calendar: calendar)] ?? 0
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            // Snap back to midnight each step. In a zone whose DST change skips midnight, the week
            // can start at 01:00; adding a day keeps 01:00, which would overshoot `today` (00:00)
            // and drop the current day from the total.
            day = calendar.startOfDay(for: next)
        }
        return total
    }

    /// Calendar-day key in the calendar's own time zone. Built from date components rather than a
    /// `DateFormatter` so it never depends on the user's locale or numbering system.
    ///
    /// The components always come from a Gregorian calendar, even when the user's calendar is
    /// Buddhist, Japanese, Chinese, or another system. Keys are stored, so they must not change if
    /// the user switches calendars later, and a lunisolar calendar's leap month would otherwise
    /// give two different days the same year-month-day numbers. Only the *labels* are Gregorian;
    /// which day a moment falls on still follows `calendar.timeZone`, and the week still starts on
    /// the user's own first weekday.
    static func dayKey(for date: Date, calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private mutating func prune(relativeTo date: Date, calendar: Calendar) {
        guard dailyCounts.count > Self.retainedDayCount,
              let cutoff = calendar.date(byAdding: .day, value: -(Self.retainedDayCount - 1), to: date)
        else { return }
        // Zero-padded keys sort chronologically, so a string comparison is a date comparison.
        let cutoffKey = Self.dayKey(for: cutoff, calendar: calendar)
        dailyCounts = dailyCounts.filter { $0.key >= cutoffKey }
    }
}
