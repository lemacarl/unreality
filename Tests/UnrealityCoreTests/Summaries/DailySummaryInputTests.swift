import Foundation
import Testing
import UnrealityCore

@Suite("Daily summary input")
struct DailySummaryInputTests {
    private typealias Fixtures = DailySummaryFixtures

    @Test("hours are ordered and counted; neighbouring days are left out")
    func counting() {
        let records = Fixtures.typicalDay.reversed() + [
            Fixtures.record(20, .unreadable), Fixtures.summarized(22, " \n"), Fixtures.record(23, .pending(attempts: 1))
        ]
        let input = Fixtures.input(records)
        #expect(input.hours.map(\.interval) == [9, 11, 15].map(Fixtures.hour))
        #expect(input.hours[1].text == "Wrote tests for the rollup\nand read the Swift docs.")
        #expect(input.noActivityHours == 1)
        // Refused, unreadable and empty text; a pending hour past the hourly run's lookback is unknown.
        #expect(input.hoursWithoutSummary == 3)
        #expect(input.waitingHours == 0 && input.isReady)
    }

    @Test("not ready until the hourly run after the day's end is due")
    func due() {
        let records = Fixtures.allHoursFinal()
        #expect(!Fixtures.input(records, now: Fixtures.day.end.addingTimeInterval(10)).isReady)
        #expect(Fixtures.input(records, now: Fixtures.justAfter).isReady)
    }

    @Test("an hour the hourly run has not handled yet, or still pending, keeps the day waiting")
    func waiting() {
        let missingLast = Fixtures.input(Fixtures.allHoursFinal(except: [23]), now: Fixtures.justAfter)
        #expect(missingLast.waitingHours == 1 && !missingLast.isReady)
        #expect(DailySummaryPrompt.request(for: missingLast) == nil)
        let pending = Fixtures.allHoursFinal(except: [5]) + [Fixtures.record(5, .pending(attempts: 2))]
        let withPending = Fixtures.input(pending, now: Fixtures.justAfter)
        #expect(withPending.waitingHours == 1 && !withPending.isReady)
        #expect(withPending.hoursWithoutSummary == 0)
        // Hours before the lookback are never tried again, so they do not wait.
        let old = Fixtures.input(Fixtures.allHoursFinal(except: [0]), now: Fixtures.day.end.addingTimeInterval(3_600))
        #expect(old.waitingHours == 0 && old.isReady)
    }

    @Test("a pending row superseded by a final row of another zone's hour is ignored")
    func superseded() {
        let shifted = DateInterval(start: Fixtures.hour(5).start.addingTimeInterval(1_800), duration: 3_600)
        let records = Fixtures.allHoursFinal(except: [5]) + [
            Fixtures.record(5, .pending(attempts: 1)), HourlySummaryRecord(hour: shifted, state: .noActivity)
        ]
        let input = Fixtures.input(records, now: Fixtures.justAfter)
        #expect(input.waitingHours == 0 && input.isReady)
        #expect(input.hoursWithoutSummary == 0)
        #expect(input.noActivityHours == 24)
    }

    @Test("the day runs from local midnight to midnight across daylight saving changes")
    func localDay() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        // 2026-03-29 12:00 UTC: Berlin springs forward that night.
        let spring = DailySummaryInput.day(containing: Date(timeIntervalSince1970: 1_774_785_600), timeZone: berlin)
        #expect(spring == DateInterval(start: Date(timeIntervalSince1970: 1_774_738_800), duration: 23 * 3_600))
        // 2026-10-25 12:00 UTC: Berlin falls back that night.
        let autumn = DailySummaryInput.day(containing: Date(timeIntervalSince1970: 1_792_929_600), timeZone: berlin)
        #expect(autumn.duration == 25 * 3_600)
        // Santiago springs forward at midnight on 2026-09-06: the day starts at 01:00 and ends at midnight.
        let santiago = try #require(TimeZone(identifier: "America/Santiago"))
        let noon = Date(timeIntervalSince1970: 1_788_706_800)
        let atMidnight = DailySummaryInput.day(containing: noon, timeZone: santiago)
        #expect(atMidnight == DateInterval(start: Date(timeIntervalSince1970: 1_788_667_200), duration: 23 * 3_600))
        let utcDay = DailySummaryInput.day(containing: Fixtures.hour(15).start, timeZone: Fixtures.utc)
        #expect(utcDay == Fixtures.day)
    }

    @Test("records read back from storage give the same input")
    func fromStorage() throws {
        let fixtures = try Fixtures()
        let stored = try fixtures.summaries.records(in: DailySummaryInput.recordRange(for: Fixtures.day))
        #expect(Fixtures.input(stored) == Fixtures.input())
    }

    @Test("descriptions never show summary text")
    func redacted() {
        let input = Fixtures.input([Fixtures.summarized(9, "ACME")])
        var dumped = ""
        dump(input, to: &dumped)
        for shown in ["\(input)", String(reflecting: input), "\(input.hours[0])", dumped] {
            #expect(!shown.contains("ACME"))
        }
    }
}
