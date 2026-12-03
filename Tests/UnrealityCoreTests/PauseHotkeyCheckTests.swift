import Testing
import UnrealityCore

@MainActor
@Suite("Pause hotkey check (#59)")
struct PauseHotkeyCheckTests {
    let store = CaptureStateStore()
    let registrar = FakeHotkeyRegistrar()
    let settings = SettingsModel(store: InMemorySettingsStore())
    let time = FakeTime()

    func makeCheck(_ hotkey: Hotkey = .defaultPause) -> (PauseHotkeyCheck, PauseHotkeyController) {
        let controller = PauseHotkeyController(store: store, registrar: registrar, hotkey: hotkey)
        return (PauseHotkeyCheck(controller: controller, settings: settings, scheduler: time), controller)
    }

    @Test("a registered but never tested shortcut is flagged as untested")
    func untested() {
        let (check, _) = makeCheck()
        #expect(check.status == .inactive)
        check.activate()
        #expect(check.status == .untested)
        #expect(check.status.needsAttention)
    }

    @Test("a refused registration is flagged as unavailable")
    func unavailable() {
        registrar.failure = .unavailable(.defaultPause, status: -9_878)
        let (check, _) = makeCheck()
        check.activate()
        #expect(check.status == .unavailable)
        #expect(check.status.needsAttention)
    }

    @Test("an unsupported shortcut is rejected before registering")
    func unsupported() {
        let optionOnly = Hotkey(keyCode: 35, modifiers: [.option, .shift], keyLabel: "P")
        let (check, controller) = makeCheck(optionOnly)
        check.activate()
        #expect(check.status == .unsupported(.needsCommandOrControl))
        #expect(registrar.registered.isEmpty)
        #expect(!controller.isActive)
        #expect(throws: HotkeyError.unsupported(optionOnly, .needsCommandOrControl)) { try controller.activate() }
    }

    @Test("a test press is consumed, verifies the shortcut and does not pause")
    func testPressVerifies() {
        let (check, _) = makeCheck()
        check.activate()
        check.beginTest()
        #expect(check.status == .testing)
        #expect(!check.status.needsAttention)
        registrar.press(.defaultPause)
        #expect(check.status == .verified)
        #expect(store.state == .running)
        // Later presses pause as usual, and the timeout no longer fires.
        registrar.press(.defaultPause)
        #expect(store.isPaused)
        time.advance(by: PauseHotkeyCheck.testWindow)
        #expect(check.status == .verified)
    }

    @Test("no press within the test window marks it not received")
    func testTimesOut() {
        let (check, _) = makeCheck()
        check.activate()
        check.beginTest()
        time.advance(by: PauseHotkeyCheck.testWindow - .seconds(1))
        #expect(check.status == .testing)
        time.advance(by: .seconds(1))
        #expect(check.status == .notReceived)
        #expect(check.status.needsAttention)
        // A late press pauses capture as normal.
        registrar.press(.defaultPause)
        #expect(store.isPaused)
        #expect(check.status == .notReceived)
    }

    @Test("a verified shortcut stays verified after relaunch; another combination does not")
    func remembered() {
        let (first, _) = makeCheck()
        first.activate()
        first.beginTest()
        registrar.press(.defaultPause)
        #expect(first.status == .verified)

        let (relaunched, _) = makeCheck()
        relaunched.activate()
        #expect(relaunched.status == .verified)

        let other = Hotkey(keyCode: 0, modifiers: [.command, .control], keyLabel: "A")
        let (changed, _) = makeCheck(other)
        changed.activate()
        #expect(changed.status == .untested)
    }

    @Test("a failed test forgets an earlier success")
    func failureForgets() {
        let (check, _) = makeCheck()
        check.activate()
        check.beginTest()
        registrar.press(.defaultPause)
        check.beginTest()
        time.advance(by: PauseHotkeyCheck.testWindow)
        #expect(check.status == .notReceived)
        #expect(settings[AppSettings.pauseHotkeyVerifiedID] == 0)
    }

    @Test("restarting a test restarts its window; cancelling restores the status")
    func restartAndCancel() {
        let (check, _) = makeCheck()
        check.activate()
        check.beginTest()
        time.advance(by: .seconds(8))
        check.beginTest()
        time.advance(by: .seconds(8))
        #expect(check.status == .testing)
        check.cancelTest()
        #expect(check.status == .untested)
        time.advance(by: PauseHotkeyCheck.testWindow)
        #expect(check.status == .untested)
        registrar.press(.defaultPause)
        #expect(store.isPaused)
    }

    @Test("a test cannot start while the shortcut is not registered")
    func noTestWhenInactive() {
        registrar.failure = .unavailable(.defaultPause, status: -1)
        let (check, _) = makeCheck()
        check.activate()
        check.beginTest()
        #expect(check.status == .unavailable)
    }

    @Test("stored IDs ignore the label and differ by key and modifiers")
    func storedIDs() {
        let relabelled = Hotkey(keyCode: 35, modifiers: [.control, .option, .command], keyLabel: "R")
        #expect(PauseHotkeyCheck.storedID(for: relabelled) == PauseHotkeyCheck.storedID(for: .defaultPause))
        let shifted = Hotkey(keyCode: 35, modifiers: [.control, .option, .command, .shift], keyLabel: "P")
        #expect(PauseHotkeyCheck.storedID(for: shifted) != PauseHotkeyCheck.storedID(for: .defaultPause))
        let zero = Hotkey(keyCode: 0, modifiers: [], keyLabel: "A")
        #expect(PauseHotkeyCheck.storedID(for: zero) == 1)
        let largest = Hotkey(keyCode: 0xFFF, modifiers: [.command, .option, .control, .shift], keyLabel: "")
        #expect(AppSettings.pauseHotkeyVerifiedRange.contains(PauseHotkeyCheck.storedID(for: largest)))
    }
}

@Suite("Hotkey validation (#59)")
struct HotkeyValidationTests {
    private func hotkey(_ keyCode: UInt32, _ modifiers: Hotkey.Modifiers) -> Hotkey {
        Hotkey(keyCode: keyCode, modifiers: modifiers, keyLabel: "")
    }

    @Test("the default shortcut is supported")
    func defaultSupported() {
        #expect(Hotkey.defaultPause.unsupportedReason == nil)
        #expect(hotkey(35, [.control, .shift]).unsupportedReason == nil)
        #expect(hotkey(0, [.command, .shift]).unsupportedReason == nil)
    }

    @Test("shortcuts without Command or Control are rejected", arguments: [
        Hotkey.Modifiers(), [.shift], [.option], [.option, .shift]
    ])
    func needsCommandOrControl(_ modifiers: Hotkey.Modifiers) {
        #expect(hotkey(35, modifiers).unsupportedReason == .needsCommandOrControl)
    }

    @Test("Command plus a key alone is rejected")
    func menuShortcuts() {
        #expect(hotkey(8, [.command]).unsupportedReason == .clashesWithMenuShortcuts)
    }

    @Test("system shortcuts are rejected", arguments: [
        (48, Hotkey.Modifiers([.command])), (49, [.command]), (49, [.control]), (21, [.command, .shift]),
        (23, [.command, .shift]), (53, [.command, .option]), (12, [.command, .control])
    ] as [(UInt32, Hotkey.Modifiers)])
    func reserved(_ keyCode: UInt32, _ modifiers: Hotkey.Modifiers) {
        #expect(hotkey(keyCode, modifiers).unsupportedReason == .reservedBySystem)
    }
}
