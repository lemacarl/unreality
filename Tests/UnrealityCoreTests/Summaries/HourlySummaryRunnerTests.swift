import Foundation
import Testing
@testable import UnrealityCore

@Suite("Hourly summary runner (#151)")
struct HourlySummaryRunnerTests {
    private typealias Rig = RunnerRig

    @Test("with summaries off nothing is flushed, read, sent or stored")
    func off() async throws {
        let client = FakeAIClient()
        let rig = try Rig(client: client, enabled: false)
        try rig.activity(inHour: 0)
        await rig.runner.runOnce()
        #expect(client.requests.isEmpty)
        #expect(rig.flushes.value.isEmpty)
        #expect(try rig.records().isEmpty)
        #expect(rig.statuses.value == [.off])
    }

    @Test("flushes at the hour, then summarises each completed hour of the last day once")
    func summarisesOnce() async throws {
        let client = FakeAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        try rig.activity(inHour: -5)
        try rig.activity(inHour: 1) // the current hour: not complete, not summarised
        await rig.runner.runOnce()

        #expect(rig.flushes.value == [SummaryFixtures.hour.end])
        #expect(client.requests.count == 2, "one batched call per hour with activity, none for empty hours")
        let records = try rig.records()
        #expect(records.count == 23, "hours that started in the last 24 hours")
        #expect(records.keys.map(\.start).min() == Rig.hour(-22).start)
        #expect(records[Rig.hour(1)] == nil)
        for offset in [0, -5] {
            #expect(records[Rig.hour(offset)] == .summarized(HourlySummary(
                hour: Rig.hour(offset), text: "Fake summary.", model: "fake-model", inputTokens: 0, outputTokens: 0
            )))
        }
        #expect(records[Rig.hour(-1)] == .noActivity)
        #expect(rig.statuses.value == [.summarizing, .idle])

        await rig.runner.runOnce()
        #expect(client.requests.count == 2, "stored hours are never sent again")
    }

    @Test("a refusal, a cut-off reply or a rejected request is stored as no summary and never resent")
    func noSummary() async throws {
        let client = FakeAIClient(results: [
            .failure(.refused),
            .success(AIResponse(text: "Worked", stopReason: .maxTokens, model: "m", inputTokens: 1, outputTokens: 1)),
            .failure(.requestTooLarge)
        ])
        let rig = try Rig(client: client)
        for offset in [0, -1, -2] { try rig.activity(inHour: offset) }
        await rig.runner.runOnce()
        await rig.runner.runOnce()
        let records = try rig.records()
        #expect(records[Rig.hour(0)] == .noSummary(.refused))
        #expect(records[Rig.hour(-1)] == .noSummary(.incomplete))
        #expect(records[Rig.hour(-2)] == .noSummary(.rejected))
        #expect(client.requests.count == 3)
    }

    @Test("a transient error leaves the hour pending until the next run, and it is given up after 3 attempts")
    func transient() async throws {
        let overloaded = AIClientError.overloaded(retryAfter: nil)
        let client = FakeAIClient(results: Array(repeating: .failure(overloaded), count: 3))
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        try rig.activity(inHour: -1)

        await rig.runner.runOnce()
        #expect(client.requests.count == 1, "the run ends: the hour before is not tried")
        #expect(try rig.records() == [Rig.hour(0): .pending(attempts: 1)])
        #expect(rig.statuses.value.last == .retrying(overloaded))

        await rig.runner.runOnce()
        #expect(try rig.records()[Rig.hour(0)] == .pending(attempts: 2))
        await rig.runner.runOnce()
        #expect(try rig.records()[Rig.hour(0)] == .noSummary(.gaveUp))
        #expect(client.requests.count == 3)

        await rig.runner.runOnce()
        #expect(client.requests.count == 4, "the given-up hour is not sent again; the next one is")
        #expect(try rig.records()[Rig.hour(-1)] != nil)
        #expect(rig.statuses.value.last == .idle)
    }

    @Test("a deferral that is not transient counts and also ends the run")
    func badRequest() async throws {
        let error = AIClientError.badRequest(errorType: "invalid_request_error")
        let client = FakeAIClient(results: [.failure(error), .failure(.cancelled)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        try rig.activity(inHour: -1)
        await rig.runner.runOnce()
        #expect(client.requests.count == 1, "a failure that hits every hour sends one request per run")
        #expect(try rig.records() == [Rig.hour(0): .pending(attempts: 1)])
        #expect(rig.statuses.value.last == .retrying(error))

        await rig.runner.runOnce()
        #expect(try rig.records()[Rig.hour(0)] == .pending(attempts: 2), "a cancelled call is counted too")
    }

    @Test("after a change to a zone off the whole hour, overlapping final hours are not resent")
    func zoneChangeKeepsFinalHours() async throws {
        let client = FakeAIClient(results: [
            .failure(.overloaded(retryAfter: nil)), .failure(.overloaded(retryAfter: nil))
        ])
        let rig = try Rig(client: client)
        for offset in -22...0 { try rig.activity(inHour: offset) }
        // UTC: hour 0 is deferred (pending 1), the run ends.
        await rig.runner.runOnce()
        // Every UTC hour from -21 to -2 is final, and -23 (before the lookback,
        // read only through the wider window); -1 and -22 have no record.
        for offset in Array(-21 ... -2) + [-23] {
            try rig.summaries.save(HourlySummaryRecord(hour: Rig.hour(offset), state: .noActivity))
        }
        rig.zone.value = TimeZone(identifier: "Asia/Kolkata") ?? .gmt // UTC+5:30
        await rig.runner.runOnce()
        // Kolkata hours start at :30, so each overlaps two UTC hours. Only the
        // one over hour -1 (no record) and hour 0 (pending) has no final overlap.
        #expect(client.requests.count == 2)
        let shifted = try rig.records().filter { Int($0.key.start.timeIntervalSince1970) % 3600 == 1800 }
        #expect(Array(shifted.values) == [.pending(attempts: 2)], "the attempt count carries over")

        await rig.runner.runOnce() // default reply: the pending hour is summarised, the run goes on
        #expect(client.requests.count == 3, "hours overlapping a final record are not resent")
        #expect(rig.statuses.value.last == .idle)
    }

    @Test("an account error pauses every hour until summaries are switched off and on, or resume()",
          arguments: [AIClientError.invalidAPIKey, .billing, .permissionDenied, .notFound, .spendLimitReached])
    func accountErrorPauses(_ error: AIClientError) async throws {
        let client = FakeAIClient(results: [.failure(error), .failure(error)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        await rig.runner.runOnce()
        #expect(rig.statuses.value.last == .paused(error))
        #expect(try rig.records().isEmpty, "a paused hour is not counted")

        await rig.runner.runOnce()
        #expect(client.requests.count == 1, "nothing is sent while paused")
        #expect(rig.statuses.value.last == .paused(error))

        rig.settings.setValue(false, for: AppSettings.aiSummariesEnabled)
        await rig.runner.runOnce()
        rig.settings.setValue(true, for: AppSettings.aiSummariesEnabled)
        await rig.runner.runOnce()
        #expect(client.requests.count == 2)
        #expect(rig.statuses.value.last == .paused(error))

        rig.runner.resume() // e.g. a new key saved, summaries still on; runs at once
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 3)
        if case .summarized? = try rig.records()[Rig.hour(0)] {} else { Issue.record("hour 0 was not summarised") }
    }

    @Test("summaries off or no key ends the run without counting the hour",
          arguments: [(AIClientError.disabled, HourlySummaryRunStatus.off), (.missingAPIKey, .missingAPIKey)])
    func settingsErrors(_ error: AIClientError, _ status: HourlySummaryRunStatus) async throws {
        let client = FakeAIClient(results: [.failure(error)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        await rig.runner.runOnce()
        #expect(rig.statuses.value.last == status)
        #expect(try rig.records().isEmpty)
        await rig.runner.runOnce()
        #expect(client.requests.count == 2)
        if case .summarized? = try rig.records()[Rig.hour(0)] {} else { Issue.record("hour 0 was not summarised") }
    }

    @Test("hours follow the time zone read at the start of each run")
    func timeZone() async throws {
        let rig = try Rig(client: FakeAIClient())
        rig.zone.value = TimeZone(identifier: "Asia/Kolkata") ?? .gmt // UTC+5:30
        await rig.runner.runOnce()
        let starts = try rig.records().keys.map(\.start)
        #expect(starts.count == 23)
        #expect(starts.allSatisfy { Int($0.timeIntervalSince1970) % 3600 == 1800 })
        #expect(rig.flushes.value == [SummaryFixtures.hour.end.addingTimeInterval(-1800)])
    }

    @Test("a sparse hour and an ungrounded reply are stored as final and never resent (#38)")
    func guardrailsAreFinal() async throws {
        let invented = AIResponse(
            text: "Edited Package.swift.", stopReason: .endTurn, model: "m", inputTokens: 1, outputTokens: 1
        )
        let client = FakeAIClient(results: [.success(invented)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: -1)
        try rig.fixtures.event("com.apple.Notes", title: "Plan", from: 10, to: 11)
        await rig.runner.runOnce()
        await rig.runner.runOnce()
        let records = try rig.records()
        #expect(records[Rig.hour(0)] == .noSummary(.insufficientData))
        #expect(records[Rig.hour(-1)] == .noSummary(.ungroundedName))
        #expect(client.requests.count == 1)
    }
}
