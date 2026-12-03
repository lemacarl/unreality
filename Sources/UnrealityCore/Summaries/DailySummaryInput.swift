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
        public let hour: DateInterval
        public let text: String

        public init(hour: DateInterval, text: String) {
            self.hour = hour
            self.text = text
        }

        public var description: String { "DailySummaryInput.Hour(\(hour.start), \(text.count) characters)" }
        public var customMirror: Mirror { Mirror(self, children: ["hour": hour], displayStyle: .struct) }
    }

    /// The local day, midnight to midnight (23 or 25 hours on a daylight
    /// saving change).
    public let day: DateInterval
    /// The summarised hours, oldest first.
    public let hours: [Hour]
    /// Hours of the day the hourly run finished without a summary.
    public let hoursWithoutSummary: Int
    /// Hours of the day still pending in the hourly run. The day is not
    /// rolled up while any is: its summary would miss them.
    public let pendingHours: Int

    /// Builds the input from the hourly records of `day`. Records of hours
    /// that do not start in `day` are ignored.
    public init(day: DateInterval, records: [HourlySummaryRecord]) {
        self.day = day
        let inDay = records
            .filter { $0.hour.start >= day.start && $0.hour.start < day.end }
            .sorted { $0.hour.start < $1.hour.start }
        var hours: [Hour] = []
        var without = 0
        var pending = 0
        for record in inDay {
            switch record.state {
            case let .summarized(summary):
                let text = summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { without += 1 } else { hours.append(Hour(hour: record.hour, text: text)) }
            case .pending: pending += 1
            case .noActivity, .noSummary, .unreadable: without += 1
            }
        }
        self.hours = hours
        hoursWithoutSummary = without
        pendingHours = pending
    }

    /// Whether every stored hour of the day is final.
    public var isReady: Bool { pendingHours == 0 }

    /// Whether there is no hourly summary to roll up.
    public var isEmpty: Bool { hours.isEmpty }

    /// The local day containing `date` in `timeZone`, from midnight to the
    /// next midnight (so 23 or 25 hours on a daylight saving change).
    public static func day(containing date: Date, timeZone: TimeZone) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return DateInterval(start: start, end: end)
    }

    public var description: String {
        "DailySummaryInput(\(day.start), \(hours.count) hours, \(hoursWithoutSummary) without, \(pendingHours) pending)"
    }
    public var customMirror: Mirror { Mirror(self, children: ["day": day], displayStyle: .struct) }
}
