import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("ScreenCaptureKitCapturer")
struct ScreenCaptureKitCapturerTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    @Test("permission is read without prompting; only requestPermission asks")
    func permission() {
        let requests = Counter()
        let capturer = ScreenCaptureKitCapturer(
            clock: FakeTime(), preflight: { false }, request: { requests.increment(); return true }
        )
        #expect(capturer.permission() == .notGranted)
        #expect(requests.value == 0)
        #expect(capturer.requestPermission() == .granted)
        #expect(requests.value == 1)
        let granted = ScreenCaptureKitCapturer(clock: FakeTime(), preflight: { true }, request: { true })
        #expect(granted.permission() == .granted)
    }

    @Test("without permission a capture throws before ScreenCaptureKit is asked, and never prompts")
    func captureWithoutPermission() async {
        let requests = Counter()
        let capturer = ScreenCaptureKitCapturer(
            clock: FakeTime(), preflight: { false }, request: { requests.increment(); return true }
        )
        await #expect(throws: ScreenCaptureError.permissionDenied) {
            try await capturer.capture(excluding: CaptureExclusion(blocklist: .defaults))
        }
        #expect(requests.value == 0)
    }

    @Test("after ScreenCaptureKit refused, a stale granted preflight is not trusted until requestPermission")
    func refusalLatch() async {
        let capturer = ScreenCaptureKitCapturer(clock: FakeTime(), preflight: { true }, request: { true })
        #expect(capturer.permission() == .granted)
        capturer.refused.set() // what a userDeclined capture does
        #expect(capturer.permission() == .notGranted)
        await #expect(throws: ScreenCaptureError.permissionDenied) {
            try await capturer.capture(excluding: CaptureExclusion(blocklist: .defaults))
        }
        #expect(capturer.requestPermission() == .granted)
        #expect(capturer.permission() == .granted)
    }

    @Test("a refused request keeps the refusal latch, so a stale preflight stays untrusted")
    func refusedRequestKeepsLatch() {
        let requests = Counter()
        let answer = Counter()
        let capturer = ScreenCaptureKitCapturer(
            clock: FakeTime(), preflight: { true }, request: { requests.increment(); return answer.value > 0 }
        )
        capturer.refused.set()
        #expect(capturer.requestPermission() == .notGranted)
        #expect(capturer.permission() == .notGranted)
        answer.increment() // the user switched it back on in System Settings
        #expect(capturer.requestPermission() == .granted)
        #expect(capturer.permission() == .granted)
        #expect(requests.value == 2)
    }

    @Test("only windows of allowed apps from other processes are included")
    func allowedWindows() {
        let exclusion = CaptureExclusion(blocklist: .defaults)
        func allows(_ bundleID: String?, pid: pid_t?) -> Bool {
            ScreenCaptureKitCapturer.allows(bundleID: bundleID, processID: pid, ownPID: 1, exclusion: exclusion)
        }
        #expect(allows("com.apple.finder", pid: 10))
        #expect(!allows("com.apple.finder", pid: 1), "Unreality's own process, even without its bundle ID")
        #expect(!allows("com.apple.mail", pid: 10))
        #expect(!allows("", pid: 10))
        #expect(!allows(AppIdentity.bundleIdentifier, pid: 10))
        #expect(!allows(nil, pid: nil), "a window without an owning app")
        #expect(!allows(nil, pid: 10))
    }

    @Test("errors map to domain and code; a declined grant is permissionDenied")
    func errorMapping() {
        let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        #expect(ScreenCaptureKitCapturer.map(declined) == .permissionDenied)
        let other = NSError(
            domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "a window title"]
        )
        #expect(ScreenCaptureKitCapturer.map(other)
            == .failed(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue))
        #expect(ScreenCaptureKitCapturer.map(ScreenCaptureError.noDisplay) == .noDisplay)
    }
}

/// Manual check (CONTRIBUTING.md, "Manual checks"): captures the real screen.
/// `UNREALITY_SCREEN_TESTS=1` prints only the permission and the image size;
/// `=save` also writes the image to a new temporary folder for the person
/// running it to look at and delete. Never attach that image anywhere.
@Suite(
    "ScreenCaptureKitCapturer integration (manual, UNREALITY_SCREEN_TESTS=1 or =save)",
    .enabled(if: ["1", "save"].contains(ProcessInfo.processInfo.environment["UNREALITY_SCREEN_TESTS"]))
)
struct ScreenCaptureKitCapturerIntegrationTests {
    @Test("captures the main display without excluded apps, or reports the missing permission")
    func capture() async throws {
        let capturer = ScreenCaptureKitCapturer()
        let permission = capturer.permission()
        print("permission: \(permission.rawValue)")
        // TextEdit stands in for an excluded app: open a TextEdit window behind the terminal.
        let blocklist = Blocklist.defaults.union(Blocklist(bundleIDPatterns: ["com.apple.TextEdit"]))
        let exclusion = CaptureExclusion(blocklist: blocklist)
        do {
            let frame = try await capturer.capture(excluding: exclusion)
            #expect(permission == .granted)
            print("Captured \(frame.image.pixelWidth)x\(frame.image.pixelHeight)")
            #expect(frame.image.pixelWidth > 0 && frame.image.pixelHeight > 0)
            if ProcessInfo.processInfo.environment["UNREALITY_SCREEN_TESTS"] == "save",
               let image = (frame.image as? ScreenshotImage)?.cgImage {
                try save(image)
            }
        } catch ScreenCaptureError.permissionDenied {
            #expect(permission == .notGranted)
            print("Captured nothing: permission denied")
        }
    }

    private func save(_ image: CGImage) throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "unreality-screen-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = folder.appending(path: "capture.png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            Issue.record("could not create the image file")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        print("Saved to \(url.path) — look, then delete the folder")
    }
}
