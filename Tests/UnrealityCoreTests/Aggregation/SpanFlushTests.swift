import Foundation
import Testing
@testable import UnrealityCore

@Suite("Flushing open spans at hour boundaries (#151)")
struct SpanFlushTests {
    typealias Fixture = AggregationFixture

    private static func flush(at seconds: TimeInterval) -> SpanAggregator.Input { .flush(Fixture.time(seconds)) }

    @Test("an open app span is written up to the flush and continues in the same session")
    func activity() {
        let outputs = Fixture.run([
            Fixture.sample("com.a", "doc", at: 900),
            Self.flush(at: 3600),
            Fixture.sample("com.a", "doc", at: 4000, trigger: .snapshot),
            Self.flush(at: 7200),
            Fixture.sample("com.b", at: 7500)
        ], endingAt: 7600)
        #expect(outputs == [
            "+s 900", "app com.a \"doc\" 900-3600", "app com.a \"doc\" 3600-7200", "app com.a \"doc\" 7200-7500",
            "app com.b 7500-7600", "-s 7600"
        ])
    }

    @Test("an open idle span is written up to the flush and stays idle")
    func idle() {
        let outputs = Fixture.run([
            Fixture.sample("com.a", at: 0),
            Fixture.idleStarted(at: 600),
            Self.flush(at: 3600),
            Fixture.idleEnded(at: 4000)
        ], endingAt: 4100)
        #expect(outputs == [
            "+s 0", "app com.a 0-600", "-s 600", "idle 600-3600", "idle 3600-4000", "+s 4000", "app com.a 4000-4100",
            "-s 4100"
        ])
    }

    @Test("nothing open, a span opened at or after the flush, or a repeated flush writes nothing")
    func nothingToFlush() {
        #expect(Fixture.run([Self.flush(at: 3600)]).isEmpty)
        #expect(Fixture.run([Fixture.sample("com.a", at: 0), Fixture.boundary(at: 10), Self.flush(at: 3600)])
            == ["+s 0", "app com.a 0-10", "-s 10"])
        #expect(Fixture.run([Fixture.sample("com.a", at: 3600), Self.flush(at: 3600)]).isEmpty)
        #expect(Fixture.run([Fixture.sample("com.a", at: 0), Self.flush(at: 3600), Self.flush(at: 3600)])
            == ["+s 0", "app com.a 0-3600"])
    }

    @Test("an input stamped before the flush is moved to it, so spans never overlap")
    func lateInput() {
        let outputs = Fixture.run([
            Fixture.sample("com.a", at: 0),
            Self.flush(at: 3600),
            Fixture.sample("com.b", at: 3590)
        ], endingAt: 3700)
        #expect(outputs == ["+s 0", "app com.a 0-3600", "app com.b 3600-3700", "-s 3700"])
    }

    @Test("a span crossing midnight is still split there when flushed")
    func midnight() {
        let outputs = Fixture.run([Fixture.sample("com.a", at: -1800), Self.flush(at: 3600)])
        #expect(outputs == ["+s -1800", "app com.a -1800-0", "app com.a 0-3600"])
    }

    @MainActor
    @Test("after a flush, an hour spent in one app is stored and its last screenshot is covered")
    func summaryInputAfterFlush() throws {
        let fixtures = try SummaryFixtures()
        let writer = RepositoryRecordWriter(repository: fixtures.activity)
        let pipeline = ActivityPipeline(
            filter: PrivacyFilter(rules: SummaryFixtures.storeRules), writer: writer, source: "test",
            calendar: Fixture.calendar(SummaryFixtures.utc)
        )
        pipeline.receive(.sample(ActivitySample(
            timestamp: SummaryFixtures.at(-30), trigger: .appActivated,
            app: FrontmostApp(bundleID: "com.apple.dt.Xcode", name: "Xcode", processID: 42), windowTitle: "Unreality"
        )))
        try fixtures.capture("com.apple.dt.Xcode", at: 59, lines: ["func flush()"])
        writer.waitUntilIdle()
        #expect(try fixtures.input().isEmpty, "the span is still open: nothing stored for the hour")

        pipeline.flush(through: SummaryFixtures.hour.end)
        writer.waitUntilIdle()
        let input = try fixtures.input()
        #expect(input.activities.map(\.appBundleID) == ["com.apple.dt.Xcode"])
        #expect(input.activities.map(\.duration) == [3600])
        #expect(input.screens.map(\.lines) == [["func flush()"]])
        #expect(pipeline.hasPendingActivity, "the span stays open after the boundary")
    }
}
