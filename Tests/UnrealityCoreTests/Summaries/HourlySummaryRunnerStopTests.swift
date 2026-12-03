import Foundation
import Testing
@testable import UnrealityCore

@Suite("Hourly summary runner: stop, rebuild cap and pause races (#151)", .timeLimit(.minutes(1)))
struct HourlySummaryRunnerStopTests {
    private typealias Rig = RunnerRig

    @Test("after stop nothing runs, not on trigger, resume or runNow, until start")
    func stopBlocksRuns() async throws {
        let client = FakeAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.stop()
        rig.runner.trigger()
        rig.runner.resume()
        await rig.runner.runNow()
        #expect(client.requests.isEmpty)
        #expect(rig.flushes.value.isEmpty)
        #expect(try rig.records().isEmpty)

        rig.runner.start()
        rig.time.advance(by: .zero)
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 1)
    }

    @Test("a tick already firing when stop() lands, or from before a later start(), starts no run")
    func staleTick() async throws {
        let client = FakeAIClient()
        let scheduler = FiringScheduler()
        let rig = try Rig(client: client, scheduler: scheduler)
        try rig.activity(inHour: 0)
        rig.runner.start()
        rig.runner.stop()
        scheduler.fire(0) // its timer was cancelled, but the handler was already running
        await rig.runner.waitUntilIdle()
        #expect(client.requests.isEmpty)

        rig.runner.start()
        scheduler.fire(0) // the old schedule's tick: no run, no second timer chain
        #expect(scheduler.count == 2)
        scheduler.fire(1)
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 1)
        #expect(scheduler.count == 3, "the current tick schedules the next one")
        rig.runner.stop()
    }

    @Test("start after stop leaves exactly one timer")
    func oneTimer() throws {
        let rig = try Rig(client: FakeAIClient())
        rig.runner.start()
        rig.runner.stop()
        rig.runner.start()
        #expect(rig.time.pendingCount == 1)
        rig.runner.stop()
        #expect(rig.time.pendingCount == 0)
    }

    @Test("start while a stopped run is still unwinding still runs the catch-up")
    func startWhileUnwinding() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.start()
        rig.time.advance(by: .zero)
        await client.waitForCalls(1)
        rig.runner.stop()
        rig.runner.start()
        rig.time.advance(by: .zero)
        await client.waitForCalls(2)
        client.release()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 2)
        if case .summarized? = try rig.records()[Rig.hour(0)] {} else { Issue.record("hour 0 was not summarised") }
        rig.runner.stop()
    }

    @Test("rule changes rebuild a call at most twice; another change defers the hour and counts it")
    func rebuildCap() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.trigger()
        await client.waitForCalls(1)
        rig.runner.rulesChanged()
        await client.waitForCalls(2)
        rig.runner.rulesChanged()
        await client.waitForCalls(3)
        rig.runner.rulesChanged()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 1 + HourlySummaryRunner.maxRebuilds)
        #expect(try rig.records() == [Rig.hour(0): .pending(attempts: 1)])
        #expect(rig.statuses.value.last == .retrying(.cancelled))
    }

    @Test("summaries switched off during a call: the reply is not stored")
    func offDuringCall() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.trigger()
        await client.waitForCalls(1)
        rig.settings.setValue(false, for: AppSettings.aiSummariesEnabled)
        client.release()
        await rig.runner.waitUntilIdle()
        #expect(try rig.records().isEmpty)
        #expect(rig.statuses.value.last == .off)
    }

    @Test("an account error from a call that started before resume does not pause again")
    func resumeDuringCall() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        rig.runner.trigger()
        await client.waitForCalls(1)
        rig.runner.resume() // e.g. a new key saved while the old key's call is in flight
        client.release(.failure(.invalidAPIKey))
        await client.waitForCalls(2)
        client.release()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 2)
        #expect(rig.statuses.value.last == .idle)
        if case .summarized? = try rig.records()[Rig.hour(0)] {} else { Issue.record("hour 0 was not summarised") }
    }
}
