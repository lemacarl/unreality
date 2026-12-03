import Testing
import UnrealityCore

/// A press just after the test window (#59 privacy review): it proves the
/// shortcut works, and it may pause capture but never resume it.
@MainActor
@Suite("Pause hotkey check: late test press (#59)")
struct PauseHotkeyLateTestTests {
    let store = CaptureStateStore()
    let registrar = FakeHotkeyRegistrar()
    let settings = SettingsModel(store: InMemorySettingsStore())
    let time = FakeTime()

    func timedOutCheck() -> PauseHotkeyCheck {
        let controller = PauseHotkeyController(store: store, registrar: registrar)
        let check = PauseHotkeyCheck(controller: controller, settings: settings, scheduler: time)
        check.activate()
        check.beginTest()
        time.advance(by: PauseHotkeyCheck.testWindow)
        return check
    }

    @Test("a late press while paused is consumed and verifies, so capture stays paused")
    func latePressWhilePaused() {
        let check = timedOutCheck()
        store.pause()
        registrar.press(.defaultPause)
        #expect(store.isPaused)
        #expect(check.status == .verified)
        #expect(settings[AppSettings.pauseHotkeyVerifiedID] == PauseHotkeyCheck.storedID(for: .defaultPause))
        // Only that one press: the next resumes as usual.
        registrar.press(.defaultPause)
        #expect(!store.isPaused)
    }

    @Test("a late press while running pauses capture and verifies")
    func latePressWhileRunning() {
        let check = timedOutCheck()
        registrar.press(.defaultPause)
        #expect(store.isPaused)
        #expect(check.status == .verified)
    }

    @Test("after the late window a press toggles and the result stays not received")
    func afterLateWindow() {
        let check = timedOutCheck()
        store.pause()
        time.advance(by: PauseHotkeyCheck.lateWindow)
        registrar.press(.defaultPause)
        #expect(!store.isPaused)
        #expect(check.status == .notReceived)
    }

    @Test("a new test or stop closes the late window")
    func newTestClosesLateWindow() {
        let check = timedOutCheck()
        check.beginTest()
        check.cancelTest()
        #expect(check.status == .notReceived)
        store.pause()
        registrar.press(.defaultPause)
        #expect(!store.isPaused)
        #expect(check.status == .notReceived)
    }
}
