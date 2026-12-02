import Foundation

/// How the app appears to macOS: a menu-bar-only accessory (no Dock icon,
/// the `LSUIElement` default) or a regular app with a Dock icon.
public enum AppActivationPolicy: Sendable, Equatable {
    case accessory
    case regular
}

/// The parts of the system's application object that bringing a window to
/// the front needs. `AppKitAppActivation` (UnrealityPlatform) is the real
/// one; tests use ``FakeAppActivation``.
@MainActor
public protocol AppActivation: AnyObject, Sendable {
    var activationPolicy: AppActivationPolicy { get }
    func setActivationPolicy(_ policy: AppActivationPolicy)
    /// Asks the system to make this app the active app.
    func activate()
    /// Orders the settings window to the front and makes it key. Returns
    /// `false` if the window does not exist (yet).
    @discardableResult
    func orderSettingsWindowFront() -> Bool
    /// Runs `work` on the main thread on a later run-loop turn, once the
    /// current event (the click that opened the window) has finished.
    func onNextRunLoopTurn(_ work: @escaping @MainActor @Sendable () -> Void)
}

/// Opens the settings window of a menu-bar-only app in front of other apps
/// (#66).
///
/// A click in the menu-bar popover does not make an `LSUIElement` app
/// active, so a window it opens can be ordered behind (or off) the frontmost
/// app's windows. While the window is open the presenter switches the app to
/// ``AppActivationPolicy/regular`` (which an accessory app needs to take
/// focus reliably), activates it, and on the next run-loop turn, when the
/// window exists, activates again and orders the window front explicitly
/// (retrying on later turns, up to ``maxOrderFrontAttempts`` in all, while
/// the window does not exist yet).
/// When the window closes it restores the accessory policy, so the Dock icon
/// only shows while settings are open.
@MainActor
public final class SettingsWindowPresenter {
    /// Run-loop turns to try ordering the window front before giving up.
    public static let maxOrderFrontAttempts = 3
    private let activation: any AppActivation
    /// True while the window is open and the presenter switched the policy.
    public private(set) var didPromoteToRegular = false

    public init(activation: any AppActivation) {
        self.activation = activation
    }

    /// Opens (or re-focuses) the settings window. `openWindow` asks the UI
    /// framework to show it, for example SwiftUI's `openSettings`.
    public func open(_ openWindow: () -> Void) {
        if activation.activationPolicy == .accessory {
            activation.setActivationPolicy(.regular)
            didPromoteToRegular = true
        }
        activation.activate()
        openWindow()
        orderFront(attemptsLeft: Self.maxOrderFrontAttempts)
    }

    private func orderFront(attemptsLeft: Int) {
        // Strong capture: the closure only lives until that turn runs.
        activation.onNextRunLoopTurn { [self] in
            activation.activate()
            if !activation.orderSettingsWindowFront(), attemptsLeft > 1 {
                orderFront(attemptsLeft: attemptsLeft - 1)
            }
        }
    }

    /// Call when the settings window closes: restores the accessory policy
    /// if ``open(_:)`` changed it.
    public func windowDidClose() {
        guard didPromoteToRegular else { return }
        didPromoteToRegular = false
        activation.setActivationPolicy(.accessory)
    }
}

/// Test double for ``AppActivation``. Records calls in order; work for the
/// next run-loop turn waits until ``runPendingWork()``.
@MainActor
public final class FakeAppActivation: AppActivation {
    public enum Call: Equatable, Sendable {
        case setActivationPolicy(AppActivationPolicy)
        case activate
        case orderSettingsWindowFront
    }

    public private(set) var activationPolicy: AppActivationPolicy
    public private(set) var calls: [Call] = []
    /// What ``orderSettingsWindowFront()`` reports.
    public var settingsWindowExists = true
    private var pending: [@MainActor @Sendable () -> Void] = []

    public init(policy: AppActivationPolicy = .accessory) {
        activationPolicy = policy
    }

    public var pendingWorkCount: Int { pending.count }

    public func setActivationPolicy(_ policy: AppActivationPolicy) {
        activationPolicy = policy
        calls.append(.setActivationPolicy(policy))
    }

    public func activate() {
        calls.append(.activate)
    }

    @discardableResult
    public func orderSettingsWindowFront() -> Bool {
        calls.append(.orderSettingsWindowFront)
        return settingsWindowExists
    }

    public func onNextRunLoopTurn(_ work: @escaping @MainActor @Sendable () -> Void) {
        pending.append(work)
    }

    /// Runs work queued for the next run-loop turn, in order.
    public func runPendingWork() {
        let work = pending
        pending = []
        work.forEach { $0() }
    }

    public func resetCalls() {
        calls = []
    }
}
