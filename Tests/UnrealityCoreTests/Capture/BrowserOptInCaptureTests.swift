import Foundation
import Testing
import UnrealityCore

/// Browsers whose site reading is off (#72) are left out of every
/// screenshot, not only skipped while in front.
@MainActor
@Suite("Screenshots leave out browsers that are off (#72)")
struct BrowserOptInCaptureTests {
    private let time = FakeTime()
    private let state = CaptureStateStore()
    private let filter = PrivacyFilter()
    private let store = InMemorySettingsStore()
    private let capturer: FakeScreenCapturer
    private let provider: OptInBrowserURLProvider

    init() {
        capturer = FakeScreenCapturer(clock: time)
        provider = OptInBrowserURLProvider(wrapping: FakeBrowserURLProvider(), settings: store)
    }

    private static let finder = FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42)

    private func makeController() -> ScreenCaptureController {
        let provider = provider
        return ScreenCaptureController(
            capturer: capturer, captureState: state, filter: filter, gate: .unblocked, scheduler: time,
            alsoExcluding: { provider.excludedBundleIDs }
        )
    }

    private func finderSample() -> ActivitySignal {
        .sample(ActivitySample(timestamp: time.now(), trigger: .appActivated, app: Self.finder, windowTitle: nil))
    }

    private func safariBrowser() throws -> KnownBrowser {
        try #require(KnownBrowser.all.first { $0.id == "safari" })
    }

    @Test("every channel of every off browser is left out; one turned on is not")
    func excludesOffBrowsers() async throws {
        let controller = makeController()
        let log = EntryLog()
        controller.start { log.record($0) }
        controller.receive(finderSample())
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        let allOff = try #require(capturer.captures.last)
        for id in ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome.canary",
                   "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"] {
            #expect(allOff.excludes(bundleID: id), "\(id)")
        }
        #expect(!allOff.excludes(bundleID: "com.apple.finder"))
        #expect(!allOff.excludes(bundleID: "org.mozilla.firefox"))

        let safari = try safariBrowser()
        store.setValue(true, for: AppSettings.browserURLsEnabled(safari))
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        let turnedOn = try #require(capturer.captures.last)
        #expect(!turnedOn.excludes(bundleID: "com.apple.Safari"))
        #expect(!turnedOn.excludes(bundleID: "com.apple.SafariTechnologyPreview"))
        #expect(turnedOn.excludes(bundleID: "com.google.Chrome"))
        #expect(log.entries == ["captured", "captured"])
    }

    @Test("a frame is discarded when a browser is turned on or off while it is taken")
    func switchDuringCapture() async throws {
        let controller = makeController()
        let log = EntryLog()
        controller.start { log.record($0) }
        controller.receive(finderSample())
        let store = store
        let safari = try safariBrowser()
        let key = AppSettings.browserURLsEnabled(safari)
        capturer.whileCapturing = { await MainActor.run { store.setValue(true, for: key) } }
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        #expect(log.entries == ["superseded"])
    }
}

@MainActor
private final class EntryLog {
    private(set) var entries: [String] = []

    func record(_ outcome: ScreenCaptureOutcome) {
        switch outcome {
        case .captured: entries.append("captured")
        case let .skipped(reason): entries.append(reason.rawValue)
        }
    }
}
