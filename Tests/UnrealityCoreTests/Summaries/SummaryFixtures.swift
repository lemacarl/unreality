import Foundation
import Testing
@testable import UnrealityCore

/// Recorded data for the hourly summary tests, stored the only way the app
/// can store it: through the privacy rules, into an in-memory database.
struct SummaryFixtures {
    /// 2026-12-02 10:00 UTC.
    static let hourStart = Date(timeIntervalSince1970: 1_796_205_600)
    static let hour = DateInterval(start: hourStart, duration: 3_600)
    static let utc = TimeZone(identifier: "UTC") ?? .gmt
    /// Keeps everything at store time, so tests decide what summary rules drop.
    static let storeRules = PrivacyRules(blocklist: .empty)

    let database: DatabaseManager
    let activity: any ActivityRepository
    let captures: any CaptureRepository

    init() throws {
        database = try DatabaseManager.inMemory()
        activity = database.activityRepository()
        // Full-size images are never stored here (`fullSize: nil`), so the folder stays empty.
        captures = try database.captureRepository(rawDirectory: TestCaptures.temporaryDirectory())
    }

    static func at(_ minute: Double) -> Date { hourStart.addingTimeInterval(minute * 60) }

    /// Stores an app event (a web event when `url` is given) from `from` to
    /// `to` minutes after the hour's start.
    func event(_ bundleID: String?, title: String?, url: String? = nil, from start: Double, to end: Double) throws {
        let sample = ActivitySample(
            timestamp: Self.at(start), trigger: .appActivated,
            app: FrontmostApp(bundleID: bundleID, name: "Display Name", processID: 42), windowTitle: title
        )
        let event = try #require(Self.storeRules.event(from: sample, until: Self.at(end), url: url, source: "test"))
        try activity.insert(event)
    }

    func idle(from start: Double, to end: Double) throws {
        try activity.insert(Self.storeRules.idleEvent(from: Self.at(start), until: Self.at(end), source: "test"))
    }

    func capture(_ bundleID: String, at minute: Double, lines: [String]) throws {
        let text = FrameText(
            capturedAt: Self.at(minute), bundleID: bundleID,
            lines: lines.map { OCRLine(text: $0, confidence: 1, boundingBox: TestCaptures.box) }
        )
        let capture = try #require(Self.storeRules.capture(
            text, thumbnail: TestCaptures.image("thumb", width: 320, height: 200), fullSize: nil
        ))
        try captures.insert(capture)
    }

    func input(rules: PrivacyRules = PrivacyRules()) throws -> HourlySummaryInput {
        HourlySummaryInput(
            hour: Self.hour, events: try activity.events(overlapping: Self.hour),
            captures: try captures.captures(in: Self.hour), rules: rules
        )
    }

    /// The hour used by the prompt fixture test.
    func storeTypicalHour() throws {
        try event("com.apple.dt.Xcode", title: "HourlySummarizer.swift — unreality", from: -10, to: 20)
        try event(
            "com.apple.Safari", title: "Typed throws",
            url: "https://developer.apple.com/documentation/swift?lang=en#top", from: 20, to: 30
        )
        try idle(from: 30, to: 40)
        try event("com.apple.Terminal", title: "zsh", from: 40, to: 70)
        try capture("com.apple.dt.Xcode", at: 5, lines: ["func summarize()", "password: hunter2"])
        try capture("com.apple.Safari", at: 25, lines: ["Typed throws", "func summarize()"])
    }
}
