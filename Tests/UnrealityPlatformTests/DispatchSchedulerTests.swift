import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("DispatchScheduler")
struct DispatchSchedulerTests {
    // Polls to a deadline instead of awaiting a continuation: `.timeLimit`
    // does not stop a hung async test, so a timer that never fired would
    // hang the run until the CI job's timeout. The deadline is generous
    // because the utility queue can be starved for several seconds on CI
    // while Vision loads its models in parallel suites (OCR, face detection).
    @Test("runs scheduled work after the delay")
    func runsWork() async throws {
        let fired = Flag()
        let work = DispatchScheduler().schedule(after: .milliseconds(10), repeating: nil) { fired.set() }
        let deadline = ContinuousClock.now + .seconds(60)
        while !fired.value, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fired.value)
        withExtendedLifetime(work) {}
    }

    @Test("cancelled work does not run")
    func cancel() async throws {
        let fired = Flag()
        let work = DispatchScheduler().schedule(after: .milliseconds(50), repeating: nil) { fired.set() }
        work.cancel()
        try await Task.sleep(for: .milliseconds(150))
        #expect(!fired.value)
    }

    @Test("intervals convert to nanoseconds without overflow")
    func intervalConversion() {
        #expect(DispatchScheduler.dispatchInterval(.milliseconds(1_500)) == .nanoseconds(1_500_000_000))
        #expect(DispatchScheduler.dispatchInterval(.seconds(Int64.max)) == .nanoseconds(.max))
    }

    @Test("SystemClock tracks the system time")
    func systemClock() {
        #expect(abs(SystemClock().now().timeIntervalSinceNow) < 1)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false
    var value: Bool { lock.withLock { storage } }
    func set() { lock.withLock { storage = true } }
}
