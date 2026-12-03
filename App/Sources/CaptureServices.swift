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
    /// Hourly summaries (#151): sends nothing unless AI summaries are on and
    /// a Claude API key is stored.
    let summaries: HourlySummaryRunner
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
    /// The hourly summary run is scheduled: from the end of the launch steps
    /// to `stop()` or delete-all. A wake triggers a run only then.
    private var summariesStarted = false
    /// Capture was running when delete-all stopped it.
    private var resumesAfterDeletion = false
    /// Maintenance was running when delete-all stopped it.
    private var resumesMaintenance = false
    /// The launch's `runtime.start()`, awaited by delete-all so capture cannot
    /// start while it deletes.
    private var startTask: Task<Void, Never>?
    /// Retention while capture waits for onboarding (#40).
    private let maintenance: CaptureMaintenance
    /// Delete-all is between `stopForDeletion()` and `resumeAfterDeletion()`;
    /// a `start()` then leaves the runtime to the resume.
    private var isDeleting = false

    init(
        database: DatabaseManager, captureState: CaptureStateStore, filter: PrivacyFilter,
        settings: any SettingsStore,
        onSummaryStatus: @escaping @Sendable (HourlySummaryRunStatus) -> Void = { _ in }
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
        let recorder = CaptureRecorder(
            captureState: captureState, filter: filter, recognizer: FrameTextRecognizer(service: VisionOCRService()),
            encoder: ImageIOCaptureEncoder(), repository: captures
        )
        // Only browsers the user turned on are asked for a URL or offered the Automation prompt (#72).
        let browserURLs = OptInBrowserURLProvider(wrapping: AppleEventBrowserURLProvider(), settings: settings)
        let controller = ScreenCaptureController(
            capturer: capturer, captureState: captureState, filter: filter, gate: gate, scheduler: main,
            alsoExcluding: { browserURLs.excludedBundleIDs }
        )
        let coordinator = ActivityCoordinator(
            source: WorkspaceActivitySource(browserURLProvider: browserURLs),
            captureState: captureState, trust: trust, filter: filter, clock: clock
        )
        let writer = RepositoryRecordWriter(repository: database.activityRepository()) { _ in
            Logger(subsystem: AppIdentity.bundleIdentifier, category: "capture").error("Writing activity failed")
        }
        let idle = IdleMonitor(source: CGEventSourceIdleSource(), clock: clock, scheduler: main, settings: settings)
        let runtime = CaptureRuntime(
            coordinator: coordinator, pipeline: ActivityPipeline(filter: filter, writer: writer), idleMonitor: idle,
            controller: controller, recorder: recorder, captureState: captureState, filter: filter,
            settings: settings, repairOpenSessions: { _ = try database.repairOpenSessions() }, captures: captures,
            makeRetention: { onReport in
                Self.retentionJob(database: database, captures: captures, settings: settings, onReport: onReport)
            }
        )
        self.runtime = runtime
        let summaries = Self.summaryRunner(
            stores: (database, captures), settings: settings, filter: filter, activity: (runtime, writer),
            onStatus: onSummaryStatus
        )
        // A blocklist or URL setting change cancels a call in flight; the hour is rebuilt.
        filter.observeRulesChanges { summaries.rulesChanged() }
        self.writer = writer
        browserAutomation = Self.browserAutomation(browserURLs, filter: filter)
        self.coordinator = coordinator
        self.controller = controller
        self.lockSource = lockSource
        self.capturer = capturer
        self.trust = trust
        self.summaries = summaries
        maintenance = Self.maintenance(database: database, captures: captures, settings: settings)
    }

    /// Running browsers that are not excluded and whose URL reading is on
    /// (#72): only those are offered the Automation prompt.
    private static func browserAutomation(
        _ browserURLs: OptInBrowserURLProvider, filter: PrivacyFilter
    ) -> BrowserAutomationModel {
        BrowserAutomationModel(
            provider: browserURLs, apps: WorkspaceRunningApps(),
            isTracked: { filter.allowsWindowTitle(for: $0) && browserURLs.isOptedIn($0) }
        )
    }

    private static func maintenance(
        database: DatabaseManager, captures: any CaptureRepository, settings: any SettingsStore
    ) -> CaptureMaintenance {
        CaptureMaintenance(
            makeJob: { retentionJob(database: database, captures: captures, settings: settings) { _ in } },
            launchCleanup: {
                _ = try? database.repairOpenSessions()
                _ = try? captures.removeUntrackedRawFiles()
            }
        )
    }

    /// Runs retention while capture waits for onboarding (#40). `start()`
    /// stops it before capture's own launch steps.
    func startMaintenance() {
        guard !isStarted else { return }
        maintenance.start()
    }

    /// Starts capture (launch steps first) and the wake and activation hooks.
    func start() {
        isStarted = true
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { services in
            services.runtime.runRetentionNow()
            // Timers do not count sleep: catch up on the hours slept through,
            // a minute later so the network is back (an offline try counts).
            Task {
                try? await Task.sleep(for: .seconds(60))
                if services.summariesStarted { services.summaries.trigger() }
            }
            services.refreshPermissions()
        }
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) { services in
            services.refreshPermissions()
        }
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Periodic screenshots and activity tracking"
        )
        // Delete-all under way: its resume starts the runtime.
        if isDeleting {
            resumesAfterDeletion = true
            return
        }
        startTask = Task {
            await maintenance.stopAndWait()
            guard isStarted else { return }
            await runtime.start()
            for step in runtime.launchFailures {
                logger.error("Capture launch step failed: \(step.rawValue, privacy: .public)")
            }
            // After the launch steps, so the first run reads repaired sessions.
            guard isStarted else { return }
            summariesStarted = true
            summaries.start()
        }
    }

    /// Stops capture and waits until the open activity span is written, so
    /// quitting right after does not lose it.
    func stop() {
        isStarted = false
        maintenance.stop()
        summariesStarted = false
        summaries.stop()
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

    /// Every permission's state for Settings > Permissions (#41), read
    /// without prompting. The camera is not used yet, so it is not read.
    var permissionRows: [PermissionRow] {
        PermissionsOverview.rows(
            screenRecording: controller.access, accessibility: coordinator.accessibilityTrust,
            browsers: browserAutomation.browsers, camera: nil
        )
    }

    /// Opens the permission's page in System Settings > Privacy & Security,
    /// where a denied or lost grant is turned back on: macOS shows its
    /// prompt only once per app (#29, #142). Opening it asks macOS nothing;
    /// screenshots resume at the next tick once Screen Recording reads
    /// granted, or after "Check Again" (``requestScreenRecording()``) where
    /// macOS still reports the old refusal.
    func openSettings(for permission: AppPermission) {
        NSWorkspace.shared.open(permission.settingsURL)
    }

    /// Shows the system Accessibility prompt (only on the user's request).
    func requestAccessibility() {
        _ = trust.requestAccess()
        coordinator.refreshAccessibilityTrust()
    }

    /// A browser's URL reading was turned on or off (#72): the browser in
    /// front is read again now, so an opt-out stops its title, URL and
    /// screenshots at once, and the Automation list follows the switches.
    func browserURLsChanged() {
        browserAutomation.refresh()
        coordinator.takeFreshSnapshot()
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

    /// The hourly summary run on the app's database, with the Claude client
    /// (Keychain key, settings switch), the filter's live rules and the
    /// capture runtime's activity flush. Logs status changes by case only.
    nonisolated private static func summaryRunner(
        stores: (database: DatabaseManager, captures: any CaptureRepository), settings: any SettingsStore,
        filter: PrivacyFilter, activity: (runtime: CaptureRuntime, writer: RepositoryRecordWriter),
        onStatus: @escaping @Sendable (HourlySummaryRunStatus) -> Void
    ) -> HourlySummaryRunner {
        let (database, captures) = stores
        let (runtime, writer) = activity
        let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "summaries")
        return HourlySummaryRunner(
            client: ClaudeAIClient(secrets: KeychainSecretStore(), settings: settings),
            activity: database.activityRepository(), captures: captures,
            summaries: database.hourlySummaryRepository(), dailySummaries: database.dailySummaryRepository(),
            settings: settings, clock: SystemClock(),
            scheduler: DispatchScheduler(), timeZone: { TimeZone.autoupdatingCurrent },
            rules: { await MainActor.run { filter.rules } },
            flushActivity: { date in
                await runtime.flushActivity(through: date)
                // The flushed span must be in the database before the hour is read.
                writer.waitUntilIdle()
            },
            onStatus: { status in
                switch status {
                case .paused, .storageFailed, .missingAPIKey:
                    logger.error("Hourly summaries: \(String(describing: status), privacy: .public)")
                case .off, .idle, .summarizing, .retrying:
                    break
                }
                onStatus(status)
            }
        )
    }

    /// Retention on a utility queue; failed steps are logged by name only.
    nonisolated private static func retentionJob(
        database: DatabaseManager, captures: any CaptureRepository, settings: any SettingsStore,
        onReport: @escaping @Sendable (RetentionReport) -> Void
    ) -> RetentionJob {
        let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "capture")
        return RetentionJob(
            captures: captures, activity: database.activityRepository(), presence: database.presenceRepository(),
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

/// Delete-all (#43): the hourly summary run and capture are stopped, and
/// their screenshot, activity, summary and retention writes finish, before
/// anything is deleted.
extension CaptureServices: DataDeletionParticipant {
    func stopForDeletion() async {
        isDeleting = true
        resumesAfterDeletion = isStarted
        resumesMaintenance = maintenance.isRunning
        await maintenance.stopAndWait()
        await startTask?.value
        // Before capture: a run flushes activity through the runtime, and a
        // call in flight must not store its reply after the delete.
        summariesStarted = false
        summaries.stop()
        await summaries.waitUntilIdle()
        await runtime.stopAndWaitForWrites()
        let writer = writer
        await Task.detached(priority: .userInitiated) {
            writer.waitUntilIdle()
            writer.discardPendingCloses()
        }.value
    }

    func resumeAfterDeletion() async {
        isDeleting = false
        if resumesMaintenance, !isStarted { maintenance.start() }
        resumesMaintenance = false
        guard resumesAfterDeletion, isStarted else { return }
        resumesAfterDeletion = false
        await runtime.start()
        guard isStarted else { return } // stopped (quit) meanwhile
        summariesStarted = true
        summaries.start()
    }
}
