import Foundation
import Testing
@testable import UnrealityCore

@Suite("Hourly summary runner scheduling and cancellation (#151)", .timeLimit(.minutes(1)))
struct HourlySummaryRunnerControlTests {
    private typealias Rig = RunnerRig

    @Test("runs at start, then half a minute after the end of every local hour")
    func schedule() async throws {
        let rig = try Rig(client: FakeAIClient())
        rig.runner.start()
        rig.runner.start() // a second start adds nothing
        #expect(rig.time.pendingCount == 1)
        rig.time.advance(by: .zero)
        await rig.runner.waitUntilIdle()
        #expect(rig.flushes.value == [SummaryFixtures.hour.end])

        rig.time.advance(by: .seconds(3600 - 1))
        await rig.runner.waitUntilIdle()
        #expect(rig.flushes.value.count == 1)
        rig.time.advance(by: .seconds(1)) // 12:00:30
        await rig.runner.waitUntilIdle()
        #expect(rig.flushes.value == [SummaryFixtures.hour.end, Rig.hour(1).end])

        rig.runner.stop()
        #expect(rig.time.pendingCount == 0)
        rig.time.advance(by: .seconds(7200))
        await rig.runner.waitUntilIdle()
        #expect(rig.flushes.value.count == 2)
    }

    @Test("the next run follows the local hour in time zones off the full hour")
    func delay() {
        let zone = TimeZone(identifier: "Asia/Kolkata") ?? .gmt // UTC+5:30: hours end at :30 UTC
        let now = SummaryFixtures.hourStart.addingTimeInterval(600) // 10:10 UTC, 15:40 local
        #expect(HourlySummaryRunner.delayUntilNextRun(after: now, in: zone) == .seconds(20 * 60 + 30))
        #expect(HourlySummaryRunner.delayUntilNextRun(after: now, in: SummaryFixtures.utc) == .seconds(50 * 60 + 30))
    }

    @Test("runs never overlap: a run asked for during one starts after it")
    func noOverlap() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.trigger()
        await client.waitForCalls(1)
        try rig.activity(inHour: -1) // arrives while the first call is in flight
        rig.runner.trigger()
        rig.runner.trigger()
        client.release()
        await client.waitForCalls(2)
        client.release()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 2)
        #expect(client.maxConcurrent == 1)
        #expect(rig.flushes.value.count == 2, "the run asked for meanwhile ran once, afterwards")
        if case .summarized? = try rig.records()[Rig.hour(-1)] {} else { Issue.record("hour -1 was not summarised") }
    }

    @Test("a rule change cancels the call in flight and the hour is built again with the new rules")
    func rulesChange() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        try rig.fixtures.event("com.apple.Terminal", title: "zsh", from: 50, to: 55)
        rig.runner.trigger()
        await client.waitForCalls(1)
        #expect(client.requests.first?.messages.first?.text.contains("com.apple.dt.Xcode") == true)

        rig.rules.value = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.apple.dt.Xcode"]))
        rig.runner.rulesChanged()
        await client.waitForCalls(2)
        let rebuilt = try #require(client.requests.last?.messages.first?.text)
        #expect(!rebuilt.contains("com.apple.dt.Xcode"))
        #expect(rebuilt.contains("com.apple.Terminal"))
        client.release()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 2)
        if case .summarized? = try rig.records()[Rig.hour(0)] {} else { Issue.record("hour 0 was not summarised") }
    }

    @Test("a rule change that leaves nothing to send stores no activity")
    func rulesChangeToEmpty() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.trigger()
        await client.waitForCalls(1)
        rig.rules.value = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.apple.dt.Xcode"]))
        rig.runner.rulesChanged()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 1)
        #expect(try rig.records()[Rig.hour(0)] == .noActivity)
    }

    @Test("resume clears an account pause and runs at once")
    func resume() async throws {
        let client = FakeAIClient(results: [.failure(.billing)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        await rig.runner.runNow()
        #expect(rig.statuses.value.last == .paused(.billing))
        rig.runner.resume()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 2)
        #expect(rig.statuses.value.last == .idle)
    }

    @Test("a reply that arrives after stop is not stored")
    func stopDropsLateReply() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.trigger()
        await client.waitForCalls(1)
        rig.runner.stop()
        client.release() // may race the cancellation: either way nothing is stored
        await rig.runner.waitUntilIdle()
        #expect(try rig.records().isEmpty)
    }

    @Test("stop cancels the call in flight and stores nothing for that hour")
    func stopCancels() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.start()
        rig.time.advance(by: .zero)
        await client.waitForCalls(1)
        rig.runner.stop()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 1)
        #expect(try rig.records().isEmpty)
        #expect(!rig.statuses.value.contains(.retrying(.cancelled)))
    }
}
