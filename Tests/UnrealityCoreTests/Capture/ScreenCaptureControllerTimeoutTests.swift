import Foundation
import Testing
import UnrealityCore

@MainActor
@Suite("ScreenCaptureController capture timeout (#108)")
struct ScreenCaptureControllerTimeoutTests {
    private let time = FakeTime()
    private let state = CaptureStateStore()
    private let capturer: FakeScreenCapturer
    private let hold = CaptureHold()

    init() {
        capturer = FakeScreenCapturer(clock: time)
    }

    private func makeController() -> ScreenCaptureController {
        ScreenCaptureController(
            capturer: capturer, captureState: state, filter: PrivacyFilter(), gate: .unblocked, scheduler: time,
            interval: .seconds(30), captureTimeout: .seconds(20)
        )
    }

    private func sample() -> ActivitySignal {
        .sample(ActivitySample(
            timestamp: time.now(), trigger: .appActivated,
            app: FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42), windowTitle: nil
        ))
    }

    /// Starts `controller` with a sample in front, recording outcomes.
    private func start(_ controller: ScreenCaptureController) -> TimeoutLog {
        let log = TimeoutLog()
        controller.start { log.record($0) }
        controller.receive(sample())
        return log
    }

    /// Makes every capture hang until ``CaptureHold/release()``.
    private func holdCaptures() {
        let hold = hold
        capturer.whileCapturing = { await hold.wait() }
    }

    /// Waits (in real time, up to 20 s) until `condition` holds.
    private func until(_ condition: () -> Bool) async throws {
        var tries = 0
        while !condition(), tries < 10_000 {
            tries += 1
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(condition())
    }

    /// Waits until `count` captures are hanging in the hold.
    private func untilHeld(_ count: Int) async throws {
        try await until { hold.entered >= count }
    }

    /// Releases held captures and waits until every abandoned one has returned.
    private func releaseAll(_ controller: ScreenCaptureController) async throws {
        hold.release()
        try await until { controller.abandonedCaptureCount == 0 }
    }

    @Test("a hung capture is abandoned after the timeout, and the next tick captures again")
    func hungCaptureTimesOut() async throws {
        let controller = makeController()
        let log = start(controller)
        holdCaptures()
        time.advance(by: .seconds(30))
        try await untilHeld(1)
        time.advance(by: .seconds(19))
        #expect(log.entries.isEmpty)
        time.advance(by: .seconds(1))
        #expect(log.entries == ["timedOut"])

        capturer.whileCapturing = nil
        time.advance(by: .seconds(10))
        await controller.waitForCapture()
        #expect(log.entries == ["timedOut", "captured 60"])

        try await releaseAll(controller)
        #expect(log.entries == ["timedOut", "captured 60"], "the late frame is discarded, not reported")
    }

    @Test("a capture that returns in time cancels its timeout")
    func timelyCaptureCancelsTimeout() async {
        let controller = makeController()
        let log = start(controller)
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        #expect(log.entries == ["captured 30"])
        #expect(time.pendingCount == 1, "only the repeating tick is left")
        time.advance(by: .seconds(25))
        #expect(log.entries == ["captured 30"])
    }

    @Test("while too many abandoned captures are outstanding no new capture starts")
    func abandonedLimit() async throws {
        let controller = makeController()
        let log = start(controller)
        holdCaptures()
        time.advance(by: .seconds(30))
        try await untilHeld(1)
        time.advance(by: .seconds(30)) // timeout at 50, second capture at 60
        try await untilHeld(2)
        time.advance(by: .seconds(30)) // timeout at 80, tick at 90 starts nothing
        #expect(log.entries == ["timedOut", "timedOut", "timedOut"])
        #expect(capturer.captures.count == ScreenCaptureController.maxAbandonedCaptures)

        try await releaseAll(controller)
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        #expect(log.entries == ["timedOut", "timedOut", "timedOut", "captured 120"])
    }

    @Test("stop cancels the timeout; after a restart a capture still hanging times out again")
    func restartKeepsTimeout() async throws {
        let controller = makeController()
        _ = start(controller)
        holdCaptures()
        time.advance(by: .seconds(30))
        try await untilHeld(1)
        controller.stop()
        #expect(time.pendingCount == 0)

        let log = start(controller)
        time.advance(by: .seconds(20)) // the re-armed timeout falls due at 50
        #expect(log.entries == ["timedOut"])
        capturer.whileCapturing = nil
        time.advance(by: .seconds(10)) // the restarted timer's first tick
        await controller.waitForCapture()
        #expect(log.entries == ["timedOut", "captured 60"])
        try await releaseAll(controller)
        #expect(log.entries == ["timedOut", "captured 60"])
    }

    @Test("after stop no timeout fires and the late frame reports nothing")
    func timeoutAfterStop() async throws {
        let controller = makeController()
        let log = start(controller)
        holdCaptures()
        time.advance(by: .seconds(30))
        try await untilHeld(1)
        controller.stop()
        time.advance(by: .seconds(60))
        #expect(controller.abandonedCaptureCount == 0, "stop cancelled the timeout")
        hold.release()
        await controller.waitForCapture()
        #expect(log.entries.isEmpty)
    }
}

/// Suspends captures until released and counts how many entered.
private final class CaptureHold: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var count = 0

    var entered: Int { lock.withLock { count } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                count += 1
                if released { return true }
                waiting.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func release() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            released = true
            defer { waiting = [] }
            return waiting
        }
        pending.forEach { $0.resume() }
    }
}

/// Outcomes as strings: `captured <seconds since start>` or the skip reason.
@MainActor
private final class TimeoutLog {
    private(set) var entries: [String] = []

    func record(_ outcome: ScreenCaptureOutcome) {
        switch outcome {
        case let .captured(frame, _): entries.append("captured \(Int(frame.capturedAt.timeIntervalSinceReferenceDate))")
        case let .skipped(reason): entries.append(reason.rawValue)
        }
    }
}
