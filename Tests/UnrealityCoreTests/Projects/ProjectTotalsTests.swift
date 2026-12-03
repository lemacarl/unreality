import Foundation
import Testing
import UnrealityCore

/// Time per project in an interval (#37).
@Suite("Project totals")
struct ProjectTotalsTests {
    private static func event(
        _ bundleID: String?, title: String? = nil, kind: ActivityEventKind? = nil, from: Double, to end: Double
    ) -> ActivityEvent {
        ProjectRuleTests.event(bundleID, title: title, kind: kind, from: from * 60, to: end * 60)
    }

    private static let rules = ProjectRuleSet([
        ProjectRule(projectID: 1, app: "com.apple.dt.Xcode"),
        ProjectRule(projectID: 2, titleContains: "Report")
    ])

    private static let hour = DateInterval(start: ProjectRuleTests.start, duration: 3600)

    @Test("sums each bucket, longest first, without idle time")
    func sums() {
        let events = [
            Self.event("com.apple.dt.Xcode", from: 0, to: 20),
            Self.event("com.apple.Pages", title: "Report", from: 20, to: 30),
            Self.event("com.apple.Notes", from: 30, to: 35),
            Self.event(nil, kind: .idle, from: 35, to: 50),
            Self.event("com.apple.dt.Xcode", from: 50, to: 55)
        ]
        #expect(ProjectTotals.compute(events: events, rules: Self.rules, in: Self.hour) == [
            ProjectTime(bucket: .project(1), seconds: 25 * 60),
            ProjectTime(bucket: .project(2), seconds: 10 * 60),
            ProjectTime(bucket: .unassigned, seconds: 5 * 60)
        ])
    }

    @Test("events are clipped to the interval; ones outside it count nothing")
    func clipped() {
        let events = [
            Self.event("com.apple.dt.Xcode", from: -10, to: 5),
            Self.event("com.apple.Notes", from: 58, to: 70),
            Self.event("com.apple.Notes", from: 60, to: 90),
            Self.event("com.apple.Notes", from: -30, to: 0)
        ]
        let spanning = [Self.event("com.apple.dt.Xcode", from: -5, to: 65)]
        #expect(ProjectTotals.compute(events: spanning, rules: Self.rules, in: Self.hour) == [
            ProjectTime(bucket: .project(1), seconds: 3600)
        ])
        #expect(ProjectTotals.compute(events: events, rules: Self.rules, in: Self.hour) == [
            ProjectTime(bucket: .project(1), seconds: 5 * 60),
            ProjectTime(bucket: .unassigned, seconds: 2 * 60)
        ])
    }

    @Test("ties: projects by id, unassigned last")
    func ties() {
        let events = [
            Self.event("com.apple.Notes", from: 0, to: 10),
            Self.event("com.apple.Pages", title: "Report", from: 10, to: 20),
            Self.event("com.apple.dt.Xcode", from: 20, to: 30)
        ]
        #expect(ProjectTotals.compute(events: events, rules: Self.rules, in: Self.hour).map(\.bucket) == [
            .project(1), .project(2), .unassigned
        ])
        #expect(ProjectTotals.compute(events: [], rules: Self.rules, in: Self.hour).isEmpty)
    }
}
