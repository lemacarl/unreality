import Foundation

extension HourlySummaryRunner {
    /// Runs now (catching up on hours missed while the app was not running),
    /// then ``delayAfterHour`` after the end of every local hour, and clears
    /// an account-error pause. Calling it again while started does nothing.
    public func start() {
        lock.withLock {
            guard work == nil else { return }
            stopped = false
            // Switching summaries on (or delete-all ending) also lifts a pause.
            pausedError = nil
            pauseGeneration += 1
            schedule(after: .zero)
        }
    }

    /// Cancels the schedule and the run under way, including a call in
    /// flight; nothing of a cancelled call is stored, and no run starts
    /// again (``trigger()``, ``resume()``, a tick already firing) until
    /// ``start()``. Call ``waitUntilIdle()`` to wait until the cancelled run
    /// has returned.
    public func stop() {
        let (scheduled, run) = lock.withLock {
            defer { work = nil; rerunRequested = false; stopped = true }
            return (work, running)
        }
        scheduled?.cancel()
        run?.cancel()
    }

    /// The blocklist or URL setting changed: cancels a call in flight, and
    /// the run sends that hour again built with the new rules. Call it only
    /// once the new rules can be read through `rules`.
    public func rulesChanged() {
        let call = lock.withLock {
            rulesGeneration += 1
            return inFlight
        }
        call?.cancel()
    }

    /// Clears a pause after an account error (the user changed the key or
    /// settings) and runs now.
    public func resume() {
        lock.withLock {
            pausedError = nil
            pauseGeneration += 1
        }
        trigger()
    }

    /// Starts a run unless one is under way; then the run under way goes
    /// round once more when it ends, so runs never overlap. Does nothing
    /// after ``stop()`` until ``start()``.
    public func trigger() {
        lock.withLock { triggerLocked() }
    }

    /// ``trigger()`` with `lock` held.
    private func triggerLocked() {
        guard !stopped else { return }
        guard running == nil else {
            rerunRequested = true
            return
        }
        // Detached: repository calls block, so never on the caller's actor.
        running = Task.detached { [self] in await loop() }
    }

    /// Schedules the next tick with `lock` held; the tick acts only while
    /// its work is still the current one, so a tick firing during or after
    /// ``stop()`` (or from before a later ``start()``) does nothing.
    private func schedule(after delay: Duration) {
        let token = SummaryTickToken()
        work = scheduler.schedule(after: delay, repeating: nil) { [weak self] in self?.tick(token) }
        tickToken = token
    }

    /// Waits until no run is under way.
    public func waitUntilIdle() async {
        while let run = lock.withLock({ running }) {
            await run.value
        }
    }

    /// Runs now (unless one is under way) and waits for it.
    public func runNow() async {
        trigger()
        await waitUntilIdle()
    }

    private func tick(_ token: SummaryTickToken) {
        let delay = Self.delayUntilNextRun(after: clock.now(), in: timeZone())
        lock.withLock {
            guard work != nil, tickToken === token else { return }
            schedule(after: delay)
            triggerLocked()
        }
    }

    private func loop() async {
        while true {
            await runOnce()
            let again = lock.withLock {
                let requested = rerunRequested && !stopped
                rerunRequested = false
                if requested && !Task.isCancelled { return true }
                running = nil
                // Cancelled by stop() and started again while unwinding: the
                // catch-up run that start() asked for runs in a fresh task.
                if requested { triggerLocked() }
                return false
            }
            if !again { return }
        }
    }

    /// From `now` to ``delayAfterHour`` after the end of the current local hour.
    static func delayUntilNextRun(after now: Date, in zone: TimeZone) -> Duration {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let end = calendar.dateInterval(of: .hour, for: now)?.end ?? now.addingTimeInterval(3600)
        return .seconds(end.timeIntervalSince(now)) + delayAfterHour
    }
}

/// Identifies one scheduled tick.
final class SummaryTickToken: Sendable {}
