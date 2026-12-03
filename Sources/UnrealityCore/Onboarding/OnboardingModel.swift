import Foundation
import Observation

/// Steps through the onboarding pages (#40) and remembers that the user
/// finished them, in ``AppSettings/onboardingCompletedVersion``.
///
/// The app starts capture only once ``isComplete`` is true: at launch if it
/// already was, otherwise from the ``onFinish(_:)`` handler. Closing the
/// window without finishing leaves it incomplete, so it is shown again.
@MainActor
@Observable
public final class OnboardingModel {
    public let pages: [OnboardingPage]
    /// Index of the page shown, always within ``pages``.
    public private(set) var index = 0
    public private(set) var isComplete: Bool
    @ObservationIgnored private let settings: any SettingsStore
    @ObservationIgnored private let version: Int
    @ObservationIgnored private var finishHandlers: [@MainActor () -> Void] = []

    /// - Parameters:
    ///   - pages: must not be empty.
    ///   - version: the version ``finish()`` stores; complete when the stored
    ///     one is at least this.
    public init(
        settings: any SettingsStore,
        pages: [OnboardingPage] = OnboardingContent.pages,
        version: Int = OnboardingContent.version
    ) {
        precondition(!pages.isEmpty, "Onboarding needs at least one page")
        precondition(version >= 1, "Version 0 means never finished")
        self.settings = settings
        self.pages = pages
        self.version = AppSettings.onboardingCompletedVersion.sanitize(version)
        isComplete = settings.value(for: AppSettings.onboardingCompletedVersion) >= self.version
    }

    public var currentPage: OnboardingPage { pages[index] }
    public var isFirstPage: Bool { index == 0 }
    public var isLastPage: Bool { index == pages.count - 1 }

    /// "Step 2 of 6", for the page header and VoiceOver.
    public var progressDescription: String { "Step \(index + 1) of \(pages.count)" }

    public func next() {
        index = min(index + 1, pages.count - 1)
    }

    public func back() {
        index = max(index - 1, 0)
    }

    /// Stores completion and calls the ``onFinish(_:)`` handlers once.
    /// Does nothing before the last page, so every page has been shown, or
    /// when already complete.
    public func finish() {
        guard isLastPage, !isComplete else { return }
        settings.setValue(version, for: AppSettings.onboardingCompletedVersion)
        isComplete = true
        let handlers = finishHandlers
        finishHandlers = []
        for handler in handlers {
            handler()
        }
    }

    /// Runs `handler` when the user finishes onboarding, or at once if it
    /// already is complete.
    public func onFinish(_ handler: @escaping @MainActor () -> Void) {
        guard !isComplete else { return handler() }
        finishHandlers.append(handler)
    }
}
