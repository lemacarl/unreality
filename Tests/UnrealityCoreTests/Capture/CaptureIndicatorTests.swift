import Testing
@testable import UnrealityCore

@Suite("Capture indicator (#162)")
struct CaptureIndicatorTests {
    private func indicator(
        _ state: CaptureState = .running, available: Bool = true, running: Bool = true,
        screenRecording: ScreenCapturePermission = .granted, skip: ScreenCaptureSkipReason? = nil
    ) -> CaptureIndicator {
        CaptureIndicator(
            state: state, isAvailable: available, isRunning: running,
            screenRecording: screenRecording, lastSkipReason: skip
        )
    }

    @Test("running when capture runs with nothing holding it back")
    func running() {
        #expect(indicator() == .running)
    }

    @Test("pausing wins over every block")
    func pausedWins() {
        #expect(indicator(.paused) == .paused)
        #expect(indicator(.paused, available: false) == .paused)
        #expect(indicator(.paused, screenRecording: .notGranted, skip: .screenLocked) == .paused)
    }

    @Test("blocked, in order: no database, not started, Screen Recording off, then the last skip")
    func blockOrder() {
        #expect(indicator(available: false, running: false) == .blocked(.unavailable))
        #expect(indicator(running: false, screenRecording: .notGranted) == .blocked(.notStarted))
        #expect(indicator(screenRecording: .notGranted, skip: .idle) == .blocked(.screenRecordingOff))
        #expect(indicator(skip: .idle) == .blocked(.idle))
    }

    static let skipMapping: [(ScreenCaptureSkipReason, CaptureIndicator)] = [
        (.noTrackedActivity, .blocked(.excluded)),
        (.screenLocked, .blocked(.screenLocked)),
        (.idle, .blocked(.idle)),
        (.lowPower, .blocked(.lowPower)),
        (.uncheckedSite, .blocked(.siteUnchecked)),
        (.browserAutomationOff, .blocked(.siteUnchecked)),
        (.browserURLsOff, .blocked(.browserURLsOff)),
        (.failed, .blocked(.screenshotsFailing)),
        (.timedOut, .blocked(.screenshotsFailing)),
        (.permissionNotGranted, .running), // the live permission decides
        (.busy, .running),
        (.superseded, .running)
    ]

    @Test("each skip reason maps to a block, or to running for a passing skip", arguments: skipMapping)
    func skips(skip: ScreenCaptureSkipReason, expected: CaptureIndicator) {
        #expect(indicator(skip: skip) == expected)
    }

    @Test("the mapping test covers every skip reason")
    func allSkipsCovered() {
        #expect(Set(Self.skipMapping.map(\.0)) == Set(ScreenCaptureSkipReason.allCases))
    }

    @Test("only nothing-recorded blocks say activity stops")
    func recordsActivity() {
        let stopping = CaptureBlockReason.allCases.filter { !$0.recordsActivity }
        #expect(stopping == [.unavailable, .notStarted, .excluded])
    }

    @Test("only blocks the user can fix need action")
    func needsAction() {
        let needing = CaptureBlockReason.allCases.filter(\.needsAction)
        #expect(needing == [.unavailable, .screenRecordingOff])
    }
}
