import Foundation
import Testing
@testable import UnrealityCore

/// A thread-safe box for values a test changes while the runner reads them.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func append<Element>(_ element: Element) where Value == [Element] { lock.withLock { stored.append(element) } }
}

/// A runner over `SummaryFixtures`' in-memory database, at 2026-12-02
/// 11:00:30 UTC (half a minute after `SummaryFixtures.hour` ends).
struct RunnerRig {
    static let now = SummaryFixtures.hour.end.addingTimeInterval(30)
    static let everything = DateInterval(start: now.addingTimeInterval(-3 * 86_400), duration: 6 * 86_400)

    let fixtures: SummaryFixtures
    let summaries: any HourlySummaryRepository
    let settings = InMemorySettingsStore()
    let time = FakeTime(start: Self.now)
    let rules = Locked(PrivacyRules())
    let zone = Locked(SummaryFixtures.utc)
    let flushes = Locked<[Date]>([])
    let statuses = Locked<[HourlySummaryRunStatus]>([])
    let runner: HourlySummaryRunner

    init(client: any AIClient, enabled: Bool = true) throws {
        fixtures = try SummaryFixtures()
        summaries = fixtures.database.hourlySummaryRepository()
        settings.setValue(enabled, for: AppSettings.aiSummariesEnabled)
        let (rules, zone, flushes, statuses) = (rules, zone, flushes, statuses)
        runner = HourlySummaryRunner(
            client: client, activity: fixtures.activity, captures: fixtures.captures, summaries: summaries,
            settings: settings, clock: time, timeZone: { zone.value }, rules: { rules.value },
            flushActivity: { flushes.append($0) }, onStatus: { statuses.append($0) }
        )
    }

    /// The hour starting `offset` hours after `SummaryFixtures.hour`.
    static func hour(_ offset: Int) -> DateInterval {
        DateInterval(start: SummaryFixtures.hourStart.addingTimeInterval(TimeInterval(offset) * 3600), duration: 3600)
    }

    /// Stores an Xcode span in the hour `offset` hours after `SummaryFixtures.hour`.
    func activity(inHour offset: Int) throws {
        let start = Double(offset) * 60
        try fixtures.event("com.apple.dt.Xcode", title: "Runner", from: start + 5, to: start + 50)
    }

    func records() throws -> [DateInterval: HourlySummaryRecord.State] {
        Dictionary(uniqueKeysWithValues: try summaries.records(in: Self.everything).map { ($0.hour, $0.state) })
    }
}
