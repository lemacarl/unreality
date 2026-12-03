import Foundation

/// What the daily rollup (#36) can send for one local day: the stored
/// hourly summaries of the hours starting in that day, oldest first.
///
/// Only hourly summary text goes in. Hours without a summary (no activity,
/// "no summary" markers, unreadable rows) are counted, never described, and
/// nothing is read from the activity or capture tables: the hourly run
/// already applied the privacy rules of its time to every hour it sent.
/// `description` and `dump` never show the text.
public struct DailySummaryInput: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// One hour's stored summary text.
    public struct Hour: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
        public let interval: DateInterval
        public let text: String

        public init(interval: DateInterval, text: String) {
            self.interval = interval
            self.text = text
        }

        public var description: String { "DailySummaryInput.Hour(\(interval.start), \(text.count) characters)" }
        public var customMirror: Mirror { Mirror(self, children: ["interval": interval], displayStyle: .struct) }
    }

    /// The local day, midnight to midnight (23 or 25 hours on a daylight
    /// saving change), from ``day(containing:timeZone:)``.
    public let day: DateInterval
    /// The zone the day was taken in; clock times are shown in it.
    public let timeZone: TimeZone
    /// The summarised hours, oldest first.
    public let hours: [Hour]
    /// Hours the hourly run found nothing to send for.
    public let noActivityHours: Int
    /// Hours the hourly run finished without a summary (refused,
    /// incomplete, rejected, gave up, insufficient data, ungrounded,
    /// unreadable, empty text). A pending row
    /// it will no longer try (older than its lookback) is not counted, like
    /// an hour with no row: both are unknown.
    public let hoursWithoutSummary: Int
    /// Hours of the day the hourly run may still summarise: a pending row
    /// or no final record yet, within its lookback. The day is not rolled
    /// up while any is, nor before the hourly run after the day's end.
    public let waitingHours: Int
    /// Whether the day has ended, the hourly run after it is due, and no
    /// hour is waiting.
    public let isReady: Bool

    /// Builds the input from hourly `records` at `now`. `day` must come
    /// from ``day(containing:timeZone:)`` with the same `timeZone`.
    ///
    /// Pass the records of `day` and of the hour before it
    /// (``recordRange(for:)``), so records stored under another time
    /// zone's hours (offsets of :30 or :45) are matched by overlap, as the
    /// hourly run matches them. Only records starting in `day` are listed.
    public init(day: DateInterval, timeZone: TimeZone, records: [HourlySummaryRecord], now: Date) {
        self.day = day
        self.timeZone = timeZone
        let finals = records.filter(\.isFinal)
        let earliest = now.addingTimeInterval(-HourlySummaryRunner.lookback)
        var hours: [Hour] = []
        var noActivity = 0
        var without = 0
        let inDay = records.filter { day.start <= $0.hour.start && $0.hour.start < day.end }
        for record in inDay.sorted(by: { $0.hour.start < $1.hour.start }) {
            switch record.state {
            case let .summarized(summary):
                let text = summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { without += 1 } else { hours.append(Hour(interval: record.hour, text: text)) }
            case .noActivity: noActivity += 1
            case .noSummary, .unreadable: without += 1
            case .pending:
                // Superseded by a final record of another zone's hour,
                // waiting (counted below), or never tried again (unknown).
                break
            }
        }
        self.hours = hours
        noActivityHours = noActivity
        hoursWithoutSummary = without
        let waiting = Self.localHours(of: day, in: timeZone).filter { hour in
            hour.start >= earliest && !finals.contains { HourlySummaryRunner.overlaps($0.hour, hour) }
        }
        waitingHours = waiting.count
        let due = day.end.addingTimeInterval(TimeInterval(HourlySummaryRunner.delayAfterHour.components.seconds))
        isReady = waiting.isEmpty && now >= due
    }

    /// Whether there is no hourly summary to roll up.
    public var isEmpty: Bool { hours.isEmpty }

    /// The interval of records to read for `day`: the day and the hour
    /// before it.
    public static func recordRange(for day: DateInterval) -> DateInterval {
        DateInterval(start: day.start.addingTimeInterval(-3_600), end: day.end)
    }

    /// The local day containing `date` in `timeZone`, from midnight to the
    /// next midnight (so 23 or 25 hours on a daylight saving change, and
    /// correct where the change happens at midnight).
    public static func day(containing date: Date, timeZone: TimeZone) -> DateInterval {
        localCalendar(timeZone).dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 0)
    }

    /// The local clock hours of `day`, oldest first.
    static func localHours(of day: DateInterval, in timeZone: TimeZone) -> [DateInterval] {
        let calendar = localCalendar(timeZone)
        var hours: [DateInterval] = []
        var cursor = day.start
        while cursor < day.end, let hour = calendar.dateInterval(of: .hour, for: cursor), hour.end > cursor {
            hours.append(hour)
            cursor = hour.end
        }
        return hours
    }

    private static func localCalendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    public var description: String {
        "DailySummaryInput(\(day.start), \(hours.count) hours, \(noActivityHours) no activity, "
            + "\(hoursWithoutSummary) without, \(waitingHours) waiting, ready: \(isReady))"
    }
    public var customMirror: Mirror { Mirror(self, children: ["day": day], displayStyle: .struct) }
}
