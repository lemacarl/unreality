import Foundation
import UnrealityCore

/// Upkeep while capture waits for onboarding (#40): closes sessions left
/// open by a crash and removes untracked raw files (capture's launch steps),
/// then runs a retention job at once and every 15 minutes, so expired data
/// is deleted on schedule although nothing is recorded. It records nothing
/// itself. Capture stops it (and waits) before
/// its own launch steps, which start capture's retention job; delete-all
/// stops it too.
@MainActor
final class CaptureMaintenance {
    private let makeJob: () -> RetentionJob
    private let launchCleanup: @Sendable () -> Void
    private var job: RetentionJob?
    /// The launch cleanup under way; awaited by `stopAndWait()`, since its
    /// session repair must not run after capture opened a session.
    private var cleanup: Task<Void, Never>?

    init(makeJob: @escaping () -> RetentionJob, launchCleanup: @escaping @Sendable () -> Void) {
        self.makeJob = makeJob
        self.launchCleanup = launchCleanup
    }

    var isRunning: Bool { job != nil }

    func start() {
        guard job == nil else { return }
        let job = makeJob()
        self.job = job
        let launchCleanup = launchCleanup
        let cleanup = Task.detached(priority: .utility) { launchCleanup() }
        self.cleanup = cleanup
        Task {
            await cleanup.value
            // Stopped meanwhile: do not start this job.
            guard self.job === job else { return }
            job.start()
        }
    }

    /// Stops the job and waits until the launch cleanup and a run under way
    /// have finished.
    func stopAndWait() async {
        if let cleanup {
            self.cleanup = nil
            await cleanup.value
        }
        guard let job else { return }
        self.job = nil
        await Task.detached(priority: .userInitiated) { job.stopAndWait() }.value
    }

    /// Stops the job without waiting (quit).
    func stop() {
        job?.stop()
        job = nil
    }
}
