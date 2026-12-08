import Foundation

/// The `from` and `to` arguments of a tool call (#230).
///
/// Each is a local date (`2026-12-07`, midnight in the user's time zone) or
/// an ISO 8601 date-time with an offset (`2026-12-07T09:00:00+01:00`). `to`
/// is exclusive and defaults to the end of `from`'s day (a date) or 24 hours
/// later (a date-time). A range longer than `maxDays` days is refused.
enum MCPRange {
    struct Problem: Error, Equatable {
        let message: String
    }

    static func parse(
        _ arguments: [String: JSONValue], calendar: Calendar, maxDays: Int
    ) -> Result<DateInterval, Problem> {
        guard let fromText = arguments["from"]?.stringValue else {
            return .failure(Problem(message: "Give \"from\" as a date (YYYY-MM-DD) or an ISO 8601 date-time."))
        }
        guard let from = date(fromText, calendar: calendar) else {
            return .failure(Problem(message: "\"from\" is not a date (YYYY-MM-DD) or an ISO 8601 date-time."))
        }
        let start = from.date
        let end: Date
        switch arguments["to"] {
        case nil, .null?:
            let next = from.isDay ? calendar.date(byAdding: .day, value: 1, to: start) : nil
            end = next ?? start.addingTimeInterval(86_400)
        case .string(let toText)?:
            guard let until = date(toText, calendar: calendar) else {
                return .failure(Problem(message: "\"to\" is not a date (YYYY-MM-DD) or an ISO 8601 date-time."))
            }
            end = until.date
        default:
            return .failure(Problem(message: "\"to\" must be a string."))
        }
        guard end > start else { return .failure(Problem(message: "\"to\" must be after \"from\".")) }
        // One hour of slack for a daylight saving day.
        guard end.timeIntervalSince(start) <= Double(maxDays) * 86_400 + 3_600 else {
            let unit = maxDays == 1 ? "1 day" : "\(maxDays) days"
            return .failure(Problem(message: "Ask for at most \(unit) at a time."))
        }
        return .success(DateInterval(start: start, end: end))
    }

    /// The instant `text` names, and whether it was a whole local date.
    static func date(_ text: String, calendar: Calendar) -> (date: Date, isDay: Bool)? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        if text.count == 10, parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
           let day = Int(parts[2]), (1...12).contains(month), (1...31).contains(day) {
            let components = DateComponents(year: year, month: month, day: day)
            guard calendar.date(from: components).map({ calendar.component(.day, from: $0) == day }) == true,
                  let date = calendar.date(from: components) else { return nil }
            return (date: date, isDay: true)
        }
        let optionSets: [ISO8601DateFormatter.Options] = [
            [.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]
        ]
        for options in optionSets {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return (date: date, isDay: false) }
        }
        return nil
    }
}
