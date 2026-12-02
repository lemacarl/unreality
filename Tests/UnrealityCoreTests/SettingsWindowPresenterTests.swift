import Testing
import UnrealityCore

@MainActor
@Suite("Settings window presenter")
struct SettingsWindowPresenterTests {
    @Test("an accessory app becomes regular and active before the window opens")
    func promotesBeforeOpening() {
        let activation = FakeAppActivation()
        let presenter = SettingsWindowPresenter(activation: activation)
        var callsWhenOpened: [FakeAppActivation.Call] = []
        presenter.open { callsWhenOpened = activation.calls }
        #expect(callsWhenOpened == [.setActivationPolicy(.regular), .activate])
        #expect(activation.activationPolicy == .regular)
        #expect(presenter.didPromoteToRegular)
    }

    @Test("orders the window front on the next run-loop turn, after it exists")
    func ordersFrontLater() {
        let activation = FakeAppActivation()
        let presenter = SettingsWindowPresenter(activation: activation)
        presenter.open {}
        #expect(!activation.calls.contains(.orderSettingsWindowFront))
        #expect(activation.pendingWorkCount == 1)
        activation.resetCalls()
        activation.runPendingWork()
        #expect(activation.calls == [.activate, .orderSettingsWindowFront])
    }

    @Test("closing the window restores the accessory policy once")
    func restoresOnClose() {
        let activation = FakeAppActivation()
        let presenter = SettingsWindowPresenter(activation: activation)
        presenter.open {}
        activation.runPendingWork()
        activation.resetCalls()
        presenter.windowDidClose()
        presenter.windowDidClose()
        #expect(activation.calls == [.setActivationPolicy(.accessory)])
        #expect(activation.activationPolicy == .accessory)
        #expect(!presenter.didPromoteToRegular)
    }

    @Test("reopening while open does not switch the policy again")
    func reopenWhileOpen() {
        let activation = FakeAppActivation()
        let presenter = SettingsWindowPresenter(activation: activation)
        presenter.open {}
        activation.resetCalls()
        var opened = 0
        presenter.open { opened += 1 }
        #expect(opened == 1)
        #expect(activation.calls == [.activate])
        presenter.windowDidClose()
        #expect(activation.activationPolicy == .accessory)
    }

    @Test("an app that is already regular is left regular when the window closes")
    func leavesRegularAppAlone() {
        let activation = FakeAppActivation(policy: .regular)
        let presenter = SettingsWindowPresenter(activation: activation)
        presenter.open {}
        presenter.windowDidClose()
        #expect(!activation.calls.contains(.setActivationPolicy(.accessory)))
        #expect(!activation.calls.contains(.setActivationPolicy(.regular)))
        #expect(activation.activationPolicy == .regular)
    }

    @Test("a close without an open changes nothing")
    func closeWithoutOpen() {
        let activation = FakeAppActivation()
        SettingsWindowPresenter(activation: activation).windowDidClose()
        #expect(activation.calls.isEmpty)
    }

    @Test("retries on later turns until the window exists")
    func retriesUntilWindowExists() {
        let activation = FakeAppActivation()
        activation.settingsWindowExists = false
        let presenter = SettingsWindowPresenter(activation: activation)
        presenter.open {}
        activation.runPendingWork()
        #expect(activation.pendingWorkCount == 1)
        activation.settingsWindowExists = true
        activation.runPendingWork()
        #expect(activation.pendingWorkCount == 0)
        #expect(activation.calls.filter { $0 == .orderSettingsWindowFront }.count == 2)
    }

    @Test("gives up after a bounded number of turns if the window never appears")
    func givesUp() {
        let activation = FakeAppActivation()
        activation.settingsWindowExists = false
        let presenter = SettingsWindowPresenter(activation: activation)
        presenter.open {}
        for _ in 0..<10 { activation.runPendingWork() }
        #expect(activation.pendingWorkCount == 0)
        let attempts = activation.calls.filter { $0 == .orderSettingsWindowFront }.count
        #expect(attempts == SettingsWindowPresenter.maxOrderFrontAttempts)
    }
}
