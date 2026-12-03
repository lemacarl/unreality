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

/// An ``AIClient`` whose calls wait until the test releases them, or until
/// their task is cancelled (then they throw `.cancelled`, like the real client).
final class GatedAIClient: AIClient, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Result<AIResponse, AIClientError>, Never>] = [:]
    private var early: [Int: Result<AIResponse, AIClientError>] = [:]
    private var order: [Int] = []
    private var lastID = 0
    private var active = 0
    private var recorded: [AIRequest] = []
    private var mostActive = 0

    var requests: [AIRequest] { lock.withLock { recorded } }
    /// The most calls that were under way at once.
    var maxConcurrent: Int { lock.withLock { mostActive } }

    func complete(_ request: AIRequest) async throws(AIClientError) -> AIResponse {
        let id = lock.withLock {
            lastID += 1
            recorded.append(request)
            order.append(lastID)
            active += 1
            mostActive = max(mostActive, active)
            return lastID
        }
        defer { lock.withLock { active -= 1 } }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready = lock.withLock { () -> Result<AIResponse, AIClientError>? in
                    if let result = early.removeValue(forKey: id) { return result }
                    waiting[id] = continuation
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: {
            self.resolve(id, .failure(.cancelled))
        }
        return try result.get()
    }

    /// Answers the oldest call still waiting.
    func release(_ result: Result<AIResponse, AIClientError> = .success(FakeAIClient.defaultResponse)) {
        guard let id = lock.withLock({ order.first }) else { return }
        resolve(id, result)
    }

    /// Waits (up to about 5 s) until `count` calls have started.
    func waitForCalls(_ count: Int) async {
        for _ in 0..<5000 where requests.count < count {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    private func resolve(_ id: Int, _ result: Result<AIResponse, AIClientError>) {
        let continuation = lock.withLock { () -> CheckedContinuation<Result<AIResponse, AIClientError>, Never>? in
            guard order.contains(id) else { return nil }
            order.removeAll { $0 == id }
            guard let continuation = waiting.removeValue(forKey: id) else {
                early[id] = result
                return nil
            }
            return continuation
        }
        continuation?.resume(returning: result)
    }
}

/// A runner over `SummaryFixtures`' in-memory database, at 2026-12-02
/// 11:00:30 UTC (half a minute after `SummaryFixtures.hour` ends).
struct RunnerRig {
    static let now = SummaryFixtures.hour.end.addingTimeInterval(30)
    static let everything = DateInterval(start: now.addingTimeInterval(-3 * 86_400), duration: 6 * 86_400)

    let fixtures: SummaryFixtures
    let summaries: any HourlySummaryRepository
    let days: any DailySummaryRepository
    let settings = InMemorySettingsStore()
    let time: FakeTime
    let rules = Locked(PrivacyRules())
    let zone = Locked(SummaryFixtures.utc)
    let flushes = Locked<[Date]>([])
    let statuses = Locked<[HourlySummaryRunStatus]>([])
    let runner: HourlySummaryRunner

    /// `now`: where the clock starts (default ``now``).
    init(client: any AIClient, enabled: Bool = true, scheduler: (any Scheduler)? = nil, now: Date = Self.now) throws {
        fixtures = try SummaryFixtures()
        time = FakeTime(start: now)
        summaries = fixtures.database.hourlySummaryRepository()
        days = fixtures.database.dailySummaryRepository()
        settings.setValue(enabled, for: AppSettings.aiSummariesEnabled)
        let (rules, zone, flushes, statuses) = (rules, zone, flushes, statuses)
        runner = HourlySummaryRunner(
            client: client, activity: fixtures.activity, captures: fixtures.captures, summaries: summaries,
            dailySummaries: days, settings: settings, clock: time, scheduler: scheduler ?? time,
            timeZone: { zone.value }, rules: { rules.value },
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

/// A scheduler whose actions run only when the test says, even after they
/// were cancelled: like a `DispatchScheduler` timer already firing.
final class FiringScheduler: Scheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled: [@Sendable () -> Void] = []

    var count: Int { lock.withLock { scheduled.count } }

    func schedule(
        after delay: Duration, repeating interval: Duration?, _ action: @escaping @Sendable () -> Void
    ) -> ScheduledWork {
        lock.withLock { scheduled.append(action) }
        return ScheduledWork {}
    }

    /// Runs the `index`th action scheduled so far.
    func fire(_ index: Int) {
        let action = lock.withLock { scheduled[index] }
        action()
    }
}
