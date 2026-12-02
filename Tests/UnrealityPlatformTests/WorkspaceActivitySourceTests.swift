import AppKit
import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@MainActor
@Suite("WorkspaceActivitySource")
struct WorkspaceActivitySourceTests {
    @Test("the trust check answers without prompting")
    func trustCheck() {
        // Only `currentState()`: `requestAccess()` would show a system prompt.
        let state = SystemAccessibilityTrust().currentState()
        #expect(AccessibilityTrustState.allCases.contains(state))
    }

    @Test("with titles refused, the snapshot is app-only; stop stops")
    func appOnlySnapshot() {
        let source = WorkspaceActivitySource()
        var samples: [ActivitySample] = []
        source.start(windowTitlePolicy: { _ in false }, handler: { samples.append($0) })
        #expect(source.isRunning)
        // CI runners may have no frontmost app, so a snapshot is optional.
        #expect(samples.count <= 1)
        #expect(samples.allSatisfy { $0.trigger == .snapshot && $0.windowTitle == nil })
        source.stop()
        #expect(!source.isRunning)
    }

    // The tests below pass apps directly and refuse every title, so no
    // Accessibility call is made.

    @Test("Unreality's own process and helper bundles are app-only and never asked about (#67)")
    func ownProcessIsAppOnly() {
        let source = WorkspaceActivitySource(clock: FakeTime(), scheduler: FakeTime())
        var asked: [FrontmostApp] = []
        var samples: [ActivitySample] = []
        source.start(
            windowTitlePolicy: { app in
                asked.append(app)
                return false
            },
            handler: { samples.append($0) }
        )
        defer { source.stop() }
        asked.removeAll()
        samples.removeAll()
        let ownPID = FrontmostApp(
            bundleID: "com.example.test-runner", name: "Tests", processID: ProcessInfo.processInfo.processIdentifier
        )
        let main = FrontmostApp(bundleID: AppIdentity.bundleIdentifier, name: "Unreality", processID: 4242)
        let helper = FrontmostApp(bundleID: "com.lemacarl.unreality.helper", name: "Helper", processID: 4243)
        for app in [ownPID, main, helper, other] {
            source.activated(app, trigger: .appActivated)
        }
        #expect(asked == [other])
        #expect(samples.map(\.app) == [ownPID, main, helper, other])
        #expect(samples.allSatisfy { $0.windowTitle == nil && $0.browserURL == nil })
        #expect([ownPID, main, helper].allSatisfy(WorkspaceActivitySource.isOwnProcess))
        #expect(!WorkspaceActivitySource.isOwnProcess(other))
    }

    @Test("an observer retry asks the policy again while the app stays frontmost, and is capped (#67)")
    func trackingRetry() {
        let time = FakeTime()
        let source = WorkspaceActivitySource(clock: time, scheduler: time)
        var asked: [FrontmostApp] = []
        source.start(
            windowTitlePolicy: { app in
                asked.append(app)
                return false
            },
            handler: { _ in }
        )
        defer { source.stop() }
        source.activated(other, trigger: .appActivated)
        asked.removeAll()

        let delays = WorkspaceActivitySource.trackingRetryDelays
        #expect(delays.count == 3)
        for (index, delay) in delays.enumerated() {
            source.scheduleTrackingRetry(for: other)
            #expect(time.pendingCount == 1)
            time.advance(by: delay - .milliseconds(1))
            #expect(asked.count == index, "not before its delay")
            time.advance(by: .milliseconds(1))
            #expect(asked.count == index + 1)
            #expect(time.pendingCount == 0, "the policy said no: no retry of its own")
        }
        source.scheduleTrackingRetry(for: other)
        #expect(time.pendingCount == 0, "capped per activation")

        source.activated(other, trigger: .appActivated)
        asked.removeAll()
        source.scheduleTrackingRetry(for: other)
        #expect(time.pendingCount == 1, "a new activation resets the cap")
        source.scheduleTrackingRetry(for: other)
        #expect(time.pendingCount == 1, "a new retry replaces the pending one")
    }

    @Test("a retry is dropped on an app switch, on no frontmost app, on stop, or for another app (#67)")
    func trackingRetryCancelled() {
        let time = FakeTime()
        let source = WorkspaceActivitySource(clock: time, scheduler: time)
        var asked: [FrontmostApp] = []
        source.start(
            windowTitlePolicy: { app in
                asked.append(app)
                return false
            },
            handler: { _ in }
        )
        let third = FrontmostApp(bundleID: "com.example.third", name: "Third", processID: 4245)
        source.activated(other, trigger: .appActivated)
        source.scheduleTrackingRetry(for: other)
        source.activated(third, trigger: .appActivated)
        #expect(time.pendingCount == 0)

        source.scheduleTrackingRetry(for: third)
        source.activated(nil, trigger: .appActivated)
        #expect(time.pendingCount == 0, "cancelled even when no app is reported")

        asked.removeAll()
        source.scheduleTrackingRetry(for: other)
        time.advance(by: .seconds(5))
        #expect(asked.isEmpty, "a retry for an app that is not frontmost reads nothing")

        let helper = FrontmostApp(bundleID: "com.lemacarl.unreality.helper", name: "Helper", processID: 4246)
        source.activated(helper, trigger: .appActivated)
        asked.removeAll()
        source.scheduleTrackingRetry(for: helper)
        time.advance(by: .seconds(5))
        #expect(asked.isEmpty, "a retry never asks about Unreality's own helpers")

        source.scheduleTrackingRetry(for: third)
        source.stop()
        #expect(time.pendingCount == 0)
        source.scheduleTrackingRetry(for: third)
        #expect(time.pendingCount == 0, "nothing is scheduled while stopped")
    }

    private let other = FrontmostApp(bundleID: "com.example.other", name: "Other", processID: 4244)
}

/// Real app switches and title changes, run on demand only (CONTRIBUTING.md,
/// "Manual checks"): it makes Finder frontmost, opens two Finder windows on
/// empty temporary folders and renames the second (the focused window's
/// title changes without a focus change). Prints counts only, never titles.
@MainActor
@Suite(
    "WorkspaceActivitySource integration",
    .enabled(if: ProcessInfo.processInfo.environment["UNREALITY_ACTIVITY_TESTS"] == "1")
)
struct WorkspaceActivitySourceIntegrationTests {
    private static let finderID = "com.apple.finder"

    @Test("app switches and Finder title changes are reported", .timeLimit(.minutes(1)))
    func appSwitchAndTitleChange() async throws {
        let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderID).first)
        let previous = NSWorkspace.shared.frontmostApplication
        try #require(previous?.bundleIdentifier != Self.finderID, "Run it from an app other than Finder")
        let trusted = SystemAccessibilityTrust().currentState() == .trusted
        var folders = try ["A", "B"].map(makeEmptyFolder)
        let source = WorkspaceActivitySource()
        var samples: [ActivitySample] = []
        var policyAsked = false
        source.start(
            windowTitlePolicy: { _ in
                policyAsked = true
                return true
            },
            handler: { samples.append($0) }
        )
        defer {
            source.stop()
            previous?.activate()
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
        }
        let finderSamples = { samples.filter { $0.app.bundleID == Self.finderID } }
        let finderActivated = { finderSamples().contains { $0.trigger == .appActivated } }
        let finderTitleChanges = { finderSamples().filter { $0.trigger == .titleChanged }.count }

        finder.activate()
        try await wait(until: finderActivated)
        // Each folder opens in a new, focused Finder window: focused-window
        // change -> AXObserver callback -> .titleChanged (only when trusted).
        for folder in folders {
            let before = finderTitleChanges()
            NSWorkspace.shared.open(folder)
            try await wait(seconds: 3) { trusted && finderTitleChanges() > before }
        }
        // Renaming the focused window's folder changes its title in place:
        // the window-level kAXTitleChangedNotification path.
        let beforeRename = finderTitleChanges()
        folders[1] = try rename(folders[1])
        try await wait(seconds: 5) { trusted && finderTitleChanges() > beforeRename }
        let renameChanges = finderTitleChanges() - beforeRename

        let titledFinder = finderSamples().filter { $0.windowTitle != nil }.count
        let titleChanges = samples.filter { $0.trigger == .titleChanged }.count
        // Counts only, never title text (it can be sensitive).
        print("Accessibility trusted: \(trusted); samples: \(samples.count); Finder samples with a title: "
            + "\(titledFinder); Finder title changes: \(finderTitleChanges()); Finder title changes after rename: "
            + "\(renameChanges); all title changes: \(titleChanges)")
        #expect(finderActivated())
        #expect(policyAsked)
        if trusted {
            #expect(titledFinder >= 1)
            #expect(finderTitleChanges() >= 1)
            #expect(renameChanges >= 1, "the focused window's own title change is reported")
        } else {
            #expect(samples.allSatisfy { $0.windowTitle == nil })
            #expect(titleChanges == 0)
        }
    }

    /// An empty temporary folder with a neutral name (its window title).
    private func makeEmptyFolder(_ suffix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("unreality-ax-test-\(UUID().uuidString)-\(suffix)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    /// Renames `folder` in place (neutral suffix) and returns its new URL.
    private func rename(_ folder: URL) throws -> URL {
        let renamed = folder.deletingLastPathComponent()
            .appendingPathComponent(folder.lastPathComponent + "-renamed", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: renamed)
        return renamed
    }

    /// Waits until `condition` holds or the deadline `seconds` from now
    /// passes (then returns anyway), checking every 100 ms.
    private func wait(seconds: Int = 5, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
