import Foundation

extension HourlySummaryRunner {
    /// Runs now (catching up on hours missed while the app was not running),
    /// then ``delayAfterHour`` after the end of every local hour. Calling it
    /// again while started does nothing.
    public func start() {
        lock.withLock {
            guard work == nil else { return }
            work = scheduler.schedule(after: .zero, repeating: nil) { [weak self] in self?.tick() }
        }
    }

    /// Cancels the schedule and the run under way, including a call in
    /// flight; nothing of a cancelled call is stored. Call ``waitUntilIdle()``
    /// to wait until the cancelled run has returned.
    public func stop() {
        let (scheduled, run) = lock.withLock {
            defer { work = nil; rerunRequested = false }
            return (work, running)
        }
        scheduled?.cancel()
        run?.cancel()
    }

    /// The blocklist or URL setting changed: cancels a call in flight, and
    /// the run sends that hour again built with the new rules.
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
        lock.withLock { pausedError = nil }
        trigger()
    }

    /// Starts a run unless one is under way; then the run under way goes
    /// round once more when it ends, so runs never overlap.
    public func trigger() {
        lock.withLock {
            guard running == nil else {
                rerunRequested = true
                return
            }
            // Detached: repository calls block, so never on the caller's actor.
            running = Task.detached { [self] in await loop() }
        }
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

    private func tick() {
        let delay = Self.delayUntilNextRun(after: clock.now(), in: timeZone())
        lock.withLock {
            guard work != nil else { return }
            work = scheduler.schedule(after: delay, repeating: nil) { [weak self] in self?.tick() }
        }
        trigger()
    }

    private func loop() async {
        while true {
            await runOnce()
            let again = lock.withLock {
                let again = rerunRequested && !Task.isCancelled
                rerunRequested = false
                if !again { running = nil }
                return again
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
