import AppKit
import os
import UnrealityCore
import UnrealityPlatform

/// The real capture stack (#108): activity tracking, screen capture, OCR,
/// storage and retention on the app's one database, run by `CaptureRuntime`.
///
/// Built once by `AppModel` and kept for the app's lifetime. Logs step names
/// only, never titles, URLs, text or images.
@MainActor
final class CaptureServices {
    let runtime: CaptureRuntime
    /// Publishes Accessibility trust; re-checked on every capture tick by the
    /// runtime and here when the app becomes active or the Mac wakes.
    let coordinator: ActivityCoordinator
    /// Publishes the Screen Recording permission.
    let controller: ScreenCaptureController
    /// Built once and kept: a fresh instance starts unlocked and misses
    /// earlier lock notifications. The presence gate must share this one
    /// instance when it is wired (#119).
    let lockSource: AnyScreenLockSource
    /// Automation permission per running browser (#142). Shares the activity
    /// source's URL provider; prompts only from a button the user pressed.
    let browserAutomation: BrowserAutomationModel
    private let capturer: ScreenCaptureKitCapturer
    private let trust: SystemAccessibilityTrust
    /// Kept so `stop()` can wait for the last activity writes before quitting.
    private let writer: RepositoryRecordWriter
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "capture")
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    /// Keeps App Nap from deferring the capture and idle timers, from `start()`
    /// to `stop()` (also while paused). As a side effect it turns off sudden
    /// and automatic termination, so `applicationWillTerminate` runs at logout.
    private var activity: (any NSObjectProtocol)?
    /// Between `start()` and `stop()`; delete-all resumes capture only then.
    private var isStarted = false
    /// Capture was running when delete-all stopped it.
    private var resumesAfterDeletion = false
    /// The launch's `runtime.start()`, awaited by delete-all so capture cannot
    /// start while it deletes.
    private var startTask: Task<Void, Never>?

    init(
        database: DatabaseManager, captureState: CaptureStateStore, filter: PrivacyFilter,
        settings: any SettingsStore
    ) throws {
        let captures = try database.captureRepository()
        let clock = SystemClock()
        let main = DispatchScheduler(queue: .main)
        let capturer = ScreenCaptureKitCapturer(clock: clock)
        let trust = SystemAccessibilityTrust()
        let lockSource = AnyScreenLockSource.system()
        let gate = CaptureGate(
            power: IOKitPowerSource(), lock: lockSource, idle: CGEventSourceIdleSource(), settings: settings
        )
        let controller = ScreenCaptureController(
            capturer: capturer, captureState: captureState, filter: filter, gate: gate, scheduler: main
        )
        let recorder = CaptureRecorder(
            captureState: captureState, filter: filter, recognizer: FrameTextRecognizer(service: VisionOCRService()),
            encoder: ImageIOCaptureEncoder(), repository: captures
        )
        let browserURLs = AppleEventBrowserURLProvider()
        let coordinator = ActivityCoordinator(
            source: WorkspaceActivitySource(browserURLProvider: browserURLs),
            captureState: captureState, trust: trust, filter: filter, clock: clock
        )
        let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "capture")
        let writer = RepositoryRecordWriter(repository: database.activityRepository()) { _ in
            logger.error("Writing activity failed")
        }
        runtime = CaptureRuntime(
            coordinator: coordinator, pipeline: ActivityPipeline(filter: filter, writer: writer),
            idleMonitor: IdleMonitor(
                source: CGEventSourceIdleSource(), clock: clock, scheduler: main, settings: settings
            ),
            controller: controller, recorder: recorder, captureState: captureState, filter: filter,
            settings: settings, repairOpenSessions: { _ = try database.repairOpenSessions() }, captures: captures,
            makeRetention: { onReport in
                Self.retentionJob(database: database, captures: captures, settings: settings, onReport: onReport)
            }
        )
        self.writer = writer
        browserAutomation = BrowserAutomationModel(
            provider: browserURLs, apps: WorkspaceRunningApps(), isTracked: { filter.allowsWindowTitle(for: $0) }
        )
        self.coordinator = coordinator
        self.controller = controller
        self.lockSource = lockSource
        self.capturer = capturer
        self.trust = trust
    }

    /// Starts capture (launch steps first) and the wake and activation hooks.
    func start() {
        isStarted = true
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { services in
            services.runtime.runRetentionNow()
            services.refreshPermissions()
        }
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) { services in
            services.refreshPermissions()
        }
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Periodic screenshots and activity tracking"
        )
        startTask = Task {
            await runtime.start()
            for step in runtime.launchFailures {
                logger.error("Capture launch step failed: \(step.rawValue, privacy: .public)")
            }
        }
    }

    /// Stops capture and waits until the open activity span is written, so
    /// quitting right after does not lose it.
    func stop() {
        isStarted = false
        runtime.stop()
        writer.waitUntilIdle()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// Re-reads the permissions without prompting.
    func refreshPermissions() {
        controller.refreshPermission()
        coordinator.refreshAccessibilityTrust()
        browserAutomation.refresh()
    }

    /// Shows the system Screen Recording prompt (only on the user's request).
    func requestScreenRecording() {
        _ = capturer.requestPermission()
        controller.refreshPermission()
    }

    /// Shows the system Accessibility prompt (only on the user's request).
    func requestAccessibility() {
        _ = trust.requestAccess()
        coordinator.refreshAccessibilityTrust()
    }

    /// Shows the system Automation prompt for one browser (only on the
    /// user's request; nothing happens unless it is undecided). After a
    /// grant the activity source takes a fresh snapshot, so a browser already
    /// in front is read now (the popover does not activate the app).
    func requestAutomation(for browser: BrowserAutomationEntry) {
        Task {
            if await browserAutomation.request(browser) == .granted { coordinator.takeFreshSnapshot() }
        }
    }

    /// Opens System Settings > Privacy & Security > Automation, where a
    /// denied browser is turned back on (macOS does not prompt again).
    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Retention on a utility queue; failed steps are logged by name only.
    nonisolated private static func retentionJob(
        database: DatabaseManager, captures: any CaptureRepository, settings: any SettingsStore,
        onReport: @escaping @Sendable (RetentionReport) -> Void
    ) -> RetentionJob {
        let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "capture")
        return RetentionJob(
            captures: captures, presence: database.presenceRepository(),
            summaries: database.hourlySummaryRepository(), settings: settings, clock: SystemClock(),
            scheduler: DispatchScheduler(),
            onReport: { report in
                for failure in report.failures {
                    logger.error("Retention step failed: \(failure.step.rawValue, privacy: .public)")
                }
                onReport(report)
            }
        )
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        _ action: @escaping @MainActor @Sendable (CaptureServices) -> Void
    ) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        observers.append((center, observer))
    }
}

/// Delete-all (#43): capture is stopped, and its screenshot, activity and
/// retention writes finish, before anything is deleted.
extension CaptureServices: DataDeletionParticipant {
    func stopForDeletion() async {
        resumesAfterDeletion = isStarted
        await startTask?.value
        await runtime.stopAndWaitForWrites()
        let writer = writer
        await Task.detached(priority: .userInitiated) {
            writer.waitUntilIdle()
            writer.discardPendingCloses()
        }.value
    }

    func resumeAfterDeletion() async {
        guard resumesAfterDeletion, isStarted else { return }
        resumesAfterDeletion = false
        await runtime.start()
    }
}
