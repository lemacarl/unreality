import Foundation
import Testing
import UnrealityPlatform

@Suite("CGEventSourceIdleSource")
struct CGEventSourceIdleSourceTests {
    @Test("reads a finite, non-negative number of seconds without a permission")
    func reads() {
        let seconds = CGEventSourceIdleSource().secondsSinceLastInput()
        #expect(seconds.isFinite)
        #expect(seconds >= 0)
    }
}
