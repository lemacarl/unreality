import Foundation
import Observation

/// Whether the global pause shortcut is known to work (#59).
public enum PauseHotkeyStatus: Sendable, Equatable {
    /// Not registered yet (`PauseHotkeyCheck.activate()` not called).
    case inactive
    /// Rejected before registration; see the reason.
    case unsupported(HotkeyUnsupportedReason)
    /// The system refused the registration.
    case unavailable
    /// Registered, but never confirmed with a test press. macOS does not
    /// say when another app holds the same combination, so it may be dead.
    case untested
    /// Waiting for the user's test press.
    case testing
    /// A test press of this shortcut reached Unreality in this session.
    case verified
    /// A test press reached Unreality in an earlier session. Not re-checked
    /// at launch: an app that took the keys since then goes unnoticed until
    /// the next test, so Settings offers one.
    case verifiedEarlier
    /// The test window ended without the press arriving: another app or a
    /// system shortcut most likely takes it.
    case notReceived

    /// True when the shortcut is not known to work, so the menu bar and
    /// Settings should flag it.
    public var needsAttention: Bool {
        switch self {
        case .verified, .verifiedEarlier, .testing, .inactive: false
        case .unsupported, .unavailable, .untested, .notReceived: true
        }
    }
}

/// Registers the pause shortcut and lets the user prove it works: during a
/// test (``beginTest()``) the next press is consumed instead of pausing, and
/// marks the shortcut verified. The verified combination is remembered
/// (``AppSettings/pauseHotkeyVerifiedID``), so it is not flagged at every
/// launch; another combination starts untested.
///
/// The check owns its controller's ``PauseHotkeyController/pressInterceptor``
/// and registration: start and stop the shortcut through the check.
///
/// A press reaching the app is the only reliable signal: Carbon's
/// `RegisterEventHotKey` succeeds even when another process holds the
/// combination and the press never arrives.
@MainActor
@Observable
public final class PauseHotkeyCheck {
    /// How long ``beginTest()`` waits for the press.
    public static let testWindow: Duration = .seconds(10)
    /// After a test times out, a press within this time still proves the
    /// shortcut works. It is consumed only while capture is paused, so a
    /// late test press can pause capture but never resume it.
    public static let lateWindow: Duration = .seconds(3)

    public private(set) var status: PauseHotkeyStatus = .inactive
    @ObservationIgnored private let controller: PauseHotkeyController
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private var timeout: ScheduledWork?
    @ObservationIgnored private var testID = 0
    /// The status before the test under way, restored by ``cancelTest()``.
    @ObservationIgnored private var statusBeforeTest: PauseHotkeyStatus = .inactive
    @ObservationIgnored private var isLateWindowOpen = false

    public init(controller: PauseHotkeyController, settings: SettingsModel, scheduler: any Scheduler) {
        self.controller = controller
        self.settings = settings
        self.scheduler = scheduler
        controller.pressInterceptor = { [weak self] in self?.consumeTestPress() ?? false }
    }

    public var hotkey: Hotkey { controller.hotkey }

    /// Settings value for `hotkey`: never 0, and the same for two hotkeys
    /// the system treats alike (the label is ignored).
    public static func storedID(for hotkey: Hotkey) -> Int {
        (Int(hotkey.keyCode & 0xFFF) << 4) + Int(hotkey.modifiers.rawValue & 0xF) + 1
    }

    /// Registers the shortcut and sets ``status``. Errors are reported
    /// through ``status``, not thrown: the menu bar remains a way to pause.
    /// Does nothing while already registered, so a test under way or a
    /// failed result is kept.
    public func activate() {
        guard !controller.isActive || status == .inactive else { return }
        do {
            try controller.activate()
            status = isRemembered ? .verifiedEarlier : .untested
        } catch let HotkeyError.unsupported(_, reason) {
            status = .unsupported(reason)
        } catch {
            status = .unavailable
        }
    }

    /// Starts a test: the next press within ``testWindow`` is consumed and
    /// marks the shortcut verified; no press marks it ``PauseHotkeyStatus/notReceived``.
    /// Does nothing unless the shortcut is registered.
    public func beginTest() {
        guard controller.isActive else { return }
        finishTest()
        let id = testID
        if status != .testing { statusBeforeTest = status }
        status = .testing
        timeout = schedule(after: Self.testWindow) { $0.testTimedOut(id) }
    }

    /// Runs `body` on the main actor after `delay`, unless `self` is gone.
    private func schedule(
        after delay: Duration, _ body: @escaping @MainActor @Sendable (PauseHotkeyCheck) -> Void
    ) -> ScheduledWork {
        scheduler.schedule(after: delay, repeating: nil) { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self.map(body) }
            } else {
                Task { @MainActor in self.map(body) }
            }
        }
    }

    /// Ends a test early without a result (for example when the window
    /// showing it closes); the status returns to what it was before.
    public func cancelTest() {
        guard status == .testing else { return }
        finishTest()
        status = statusBeforeTest
    }

    /// Unregisters the shortcut and ends any test without a result. Stop
    /// it here, not on the controller, so ``status`` stays true.
    public func stop() {
        finishTest()
        controller.stop()
        status = .inactive
    }

    private var isRemembered: Bool {
        settings[AppSettings.pauseHotkeyVerifiedID] == Self.storedID(for: hotkey)
    }

    private func consumeTestPress() -> Bool {
        if status == .testing {
            markVerified()
            return true
        }
        guard isLateWindowOpen, status == .notReceived else { return false }
        // The press did arrive, just late: never let it resume capture.
        markVerified()
        return controller.isCapturePaused
    }

    private func markVerified() {
        finishTest()
        settings[AppSettings.pauseHotkeyVerifiedID] = Self.storedID(for: hotkey)
        status = .verified
    }

    private func testTimedOut(_ id: Int) {
        guard id == testID, status == .testing else { return }
        finishTest()
        // Forget an earlier success: the combination stopped working.
        settings.reset(AppSettings.pauseHotkeyVerifiedID)
        status = .notReceived
        isLateWindowOpen = true
        let lateID = testID
        timeout = schedule(after: Self.lateWindow) { check in
            guard check.testID == lateID else { return }
            check.isLateWindowOpen = false
        }
    }

    private func finishTest() {
        timeout?.cancel()
        timeout = nil
        isLateWindowOpen = false
        testID += 1
    }
}
