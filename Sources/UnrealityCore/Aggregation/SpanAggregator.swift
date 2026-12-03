import Foundation

/// Turns a stream of filtered samples, anonymous boundaries and idle
/// transitions into non-overlapping spans and sessions (#21).
///
/// Pure and deterministic: no clock, no I/O, no privacy rules. The same
/// inputs (and calendar) always give the same outputs. Feed it the samples
/// that left `ActivityCoordinator` (already filtered); ``ActivityPipeline``
/// turns its spans into `FilteredEvent`s through the live `PrivacyFilter`.
///
/// Rules:
/// - A span lasts from its sample until the next input that changes what
///   is in use. A sample whose stored content (bundle ID, window title, and
///   any field added to `ActivitySample` later) equals the open span's
///   continues it, whatever its trigger, so a repeated `.snapshot` for the
///   same app (for example after a trust-grant restart, #67) adds nothing.
///   The process ID and display name are not stored and do not split spans.
/// - A boundary ends the open span (activity or idle) and the session, and
///   forgets the frontmost app: nothing is attributed until the next sample.
/// - `idleStarted` marks the user idle until `idleEnded` (repeats of either
///   are ignored). If an activity span is open, it ends that span and the
///   session and opens an idle span; otherwise (after a boundary: paused,
///   stopped or in an excluded app) it opens nothing, so idle is never
///   stored for that time. `idleEnded` ends the idle span and resumes the
///   app frontmost at that moment, if any, in a new session.
/// - A sample while the user is idle does not end idle: it only changes
///   which app resumes (an app can come to the front without input, for
///   example when another quits). If no span is open (the sample follows a
///   boundary), an idle span opens at the sample, so idle reported during
///   paused or excluded time starts counting only once tracking resumes.
/// - Spans are split at local midnight (per `calendar`), so every emitted
///   span lies within one calendar day. Sessions are not split.
/// - `flush(date)` writes the part of the open span (activity or idle)
///   before `date` and keeps it open from `date`, in the same session, so
///   a long span is stored up to an hour boundary before the hour is
///   summarised (#151). It ends nothing and changes no other state; with no span
///   open, or one opened at or after `date`, it emits nothing.
/// - Zero-length spans are never emitted. An input timestamped earlier than
///   the previous one is treated as happening at the previous one, so
///   output never goes backwards or overlaps.
/// - Activity spans are emitted inside a session (`sessionStarted` before,
///   `sessionEnded` after); idle spans are emitted outside any session. A
///   session is emitted only once its first non-empty span completes, so
///   there are no empty sessions.
public struct SpanAggregator: Sendable {
    public enum Input: Sendable, Equatable {
        case sample(ActivitySample)
        case boundary(ActivityBoundary)
        case idleStarted(Date)
        case idleEnded(Date)
        /// Write the open span up to the date and keep it open from there.
        case flush(Date)
    }

    public enum Output: Sendable, Equatable {
        case sessionStarted(Date)
        /// `sample` (with `timestamp` set to the span's start) was in use
        /// until `end`.
        case activity(ActivitySample, until: Date)
        case idle(DateInterval)
        case sessionEnded(Date)
    }

    private enum OpenSpan: Sendable {
        case activity(ActivitySample)
        case idle(since: Date)
    }

    private let calendar: Calendar
    private var open: OpenSpan?
    /// The app frontmost now, resumed when idle ends.
    private var frontmost: ActivitySample?
    /// Between `idleStarted` and `idleEnded`, whether or not an idle span is open.
    private var userIdle = false
    /// Start of the current session, if one is open.
    private var sessionStart: Date?
    /// Whether `sessionStarted` was emitted for the current session.
    private var sessionEmitted = false
    private var lastTime: Date?

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    /// Aggregates `inputs` from a fresh state and, if `end` is given, ends
    /// whatever is still open at `end` (as a boundary would).
    public static func aggregate(_ inputs: [Input], calendar: Calendar, endingAt end: Date? = nil) -> [Output] {
        var aggregator = SpanAggregator(calendar: calendar)
        var outputs = inputs.flatMap { aggregator.consume($0) }
        if let end { outputs += aggregator.consume(.boundary(ActivityBoundary(timestamp: end))) }
        return outputs
    }

    /// Whether a span or session is open (output still pending).
    public var isOpen: Bool { open != nil || sessionStart != nil }

    /// Applies `input` and returns what it completed, in order.
    public mutating func consume(_ input: Input) -> [Output] {
        var outputs: [Output] = []
        switch input {
        case let .sample(sample):
            var sample = sample
            sample.timestamp = advance(to: sample.timestamp)
            receive(sample, into: &outputs)
        case let .boundary(boundary):
            let time = advance(to: boundary.timestamp)
            closeOpenSpan(at: time, into: &outputs)
            endSession(at: time, into: &outputs)
            frontmost = nil
        case let .idleStarted(date):
            let time = advance(to: date)
            guard !userIdle else { break }
            userIdle = true
            // Only from tracked activity: never inside paused, stopped or excluded time.
            guard case .activity = open else { break }
            closeOpenSpan(at: time, into: &outputs)
            endSession(at: time, into: &outputs)
            open = .idle(since: time)
        case let .idleEnded(date):
            let time = advance(to: date)
            guard userIdle else { break }
            userIdle = false
            guard case .idle = open else { break }
            closeOpenSpan(at: time, into: &outputs)
            if var resumed = frontmost {
                resumed.timestamp = time
                startActivity(resumed, into: &outputs)
            }
        case let .flush(date):
            flush(at: date, into: &outputs)
        }
        return outputs
    }

    private mutating func receive(_ sample: ActivitySample, into outputs: inout [Output]) {
        if userIdle {
            frontmost = sample
            if open == nil { open = .idle(since: sample.timestamp) }
            return
        }
        if case let .activity(current) = open, Self.sameContent(current, sample) {
            frontmost = current
            return
        }
        closeOpenSpan(at: sample.timestamp, into: &outputs)
        startActivity(sample, into: &outputs)
    }

    private mutating func startActivity(_ sample: ActivitySample, into outputs: inout [Output]) {
        if sessionStart == nil {
            sessionStart = sample.timestamp
            sessionEmitted = false
        }
        open = .activity(sample)
        frontmost = sample
    }

    private mutating func closeOpenSpan(at end: Date, into outputs: inout [Output]) {
        switch open {
        case let .activity(sample):
            let pieces = splitAtMidnight(from: sample.timestamp, to: end)
            if let start = sessionStart, !sessionEmitted, !pieces.isEmpty {
                sessionEmitted = true
                outputs.append(.sessionStarted(start))
            }
            for piece in pieces {
                var part = sample
                part.timestamp = piece.start
                outputs.append(.activity(part, until: piece.end))
            }
        case let .idle(since):
            outputs += splitAtMidnight(from: since, to: end).map { .idle($0) }
        case nil:
            break
        }
        open = nil
    }

    private mutating func flush(at date: Date, into outputs: inout [Output]) {
        switch open {
        case let .activity(sample) where sample.timestamp < date:
            closeOpenSpan(at: date, into: &outputs)
            var rest = sample
            rest.timestamp = date
            open = .activity(rest)
        case let .idle(since) where since < date:
            closeOpenSpan(at: date, into: &outputs)
            open = .idle(since: date)
        default:
            return
        }
        // Later inputs are clamped to `date`, so the rest never overlaps what was written.
        lastTime = max(lastTime ?? date, date)
    }

    private mutating func endSession(at time: Date, into outputs: inout [Output]) {
        guard sessionStart != nil else { return }
        if sessionEmitted { outputs.append(.sessionEnded(time)) }
        sessionStart = nil
        sessionEmitted = false
    }

    /// Clamps `date` so time never goes backwards.
    private mutating func advance(to date: Date) -> Date {
        let time = max(date, lastTime ?? date)
        lastTime = time
        return time
    }

    /// `start..<end` cut at each local midnight; empty pieces are dropped.
    private func splitAtMidnight(from start: Date, to end: Date) -> [DateInterval] {
        guard end > start else { return [] }
        var pieces: [DateInterval] = []
        var pieceStart = start
        while let midnight = nextMidnight(after: pieceStart), midnight < end {
            pieces.append(DateInterval(start: pieceStart, end: midnight))
            pieceStart = midnight
        }
        pieces.append(DateInterval(start: pieceStart, end: end))
        return pieces
    }

    /// Start of the next calendar day. `dateInterval(of:for:)` rather than
    /// adding a day to `startOfDay`: where daylight saving starts at
    /// midnight (America/Santiago, Asia/Beirut, ...) a day can start at
    /// 01:00, and adding a day would keep that wall-clock time.
    private func nextMidnight(after date: Date) -> Date? {
        guard let next = calendar.dateInterval(of: .day, for: date)?.end, next > date else { return nil }
        return next
    }

    /// Whether `lhs` and `rhs` would store the same event: everything but
    /// the time, the trigger and the fields that are never stored.
    /// Samples arrive already filtered, so `browserURL` holds the redacted
    /// URL (#19): a query or fragment change does not split spans that
    /// store the same redacted URL. Why a URL was unreadable is never
    /// stored, so a change of reason does not split a span either.
    static func sameContent(_ lhs: ActivitySample, _ rhs: ActivitySample) -> Bool {
        normalised(lhs) == normalised(rhs)
    }

    private static func normalised(_ sample: ActivitySample) -> ActivitySample {
        var sample = sample
        sample.timestamp = .distantPast
        sample.trigger = .snapshot
        sample.app.processID = 0
        sample.app.name = nil
        if case .unreadable? = sample.browserURL { sample.browserURL = .unreadable(.failed) }
        return sample
    }
}
