import Foundation

/// Why ``CaptureRecorder`` did not store a captured frame. Carries no
/// captured data.
public enum CaptureRecordDropReason: String, Error, Sendable, Equatable, CaseIterable {
    /// Capture was paused, resumed, stopped, or the blocklist changed while
    /// the frame was being read; OCR is not cancellable, so its result is
    /// thrown away instead.
    case superseded
    /// The current rules exclude the frame's app, it is Unreality itself, or
    /// it has no bundle ID (``PrivacyRules/capture(_:thumbnail:fullSize:)``).
    case excludedApp
    /// Text recognition failed.
    case recognitionFailed
    /// Encoding the thumbnail or full-size image failed, or the thumbnail
    /// came out larger than the store accepts.
    case encodingFailed
    /// Writing to the capture store failed.
    case storageFailed
}

/// What ``CaptureRecorder`` reports for every captured frame.
public enum CaptureRecordOutcome: Sendable, Equatable {
    case stored(StoredCapture)
    case dropped(CaptureRecordDropReason)
}

/// Turns ``ScreenCaptureController``'s captured frames into stored captures
/// (#26): reads the text (``FrameTextRecognizer``), encodes a thumbnail and,
/// if ``keepsFullSize``, the full-size image, then stores them through the
/// privacy rules (``PrivacyFilter/capture(_:thumbnail:fullSize:)``).
///
/// Recognition and encoding run off the main actor and cannot be cancelled,
/// so the result is checked again when they finish. It is dropped
/// (``CaptureRecordDropReason/superseded``) if, since the frame was handed
/// over, capture was paused or resumed, the recorder was stopped, or the
/// blocklist changed; and the bundle ID is checked against the rules current
/// at that moment. The same check runs again after the database write, and
/// a capture that is no longer current is deleted again (only a crash in
/// between leaves it). Skipped ticks are ignored. Nothing is logged.
///
/// The blocklist is snapshotted when ``receive(_:)`` is called, so it must be
/// called synchronously from ``ScreenCaptureController``'s sink: an
/// asynchronous hop in between would let a site blocked meanwhile through.
/// Before deleting everything, call ``stop()`` and then
/// ``waitForPending()``: `stop()` does not cancel a write already under way.
@MainActor
public final class CaptureRecorder {
    /// The longer side of a stored thumbnail, in pixels.
    nonisolated public static let thumbnailMaxPixelSize = FilteredCapture.maxThumbnailPixelSize

    /// Whether the full-size image is kept (for the raw-capture window, #27).
    /// Read when a frame is handed over; capture wiring turns it off while
    /// raw-capture retention is failing (#108).
    public var keepsFullSize: Bool
    /// True between ``start(_:)`` and ``stop()``.
    public private(set) var isActive = false

    private let captureState: CaptureStateStore
    private let filter: PrivacyFilter
    private let recognizer: FrameTextRecognizer
    private let encoder: any CaptureImageEncoder
    private let repository: any CaptureRepository
    private var sink: (@MainActor (CaptureRecordOutcome) -> Void)?
    private var subscription: CaptureStateSubscription?
    /// Bumped by every pause, resume, start and stop.
    private var generation = 0
    /// Bumped by every ``start(_:)``, so a frame from an earlier session is
    /// never reported to a later sink.
    private var session = 0
    private var pending: [Int: Task<Void, Never>] = [:]
    private var nextTaskID = 0

    public init(
        captureState: CaptureStateStore, filter: PrivacyFilter, recognizer: FrameTextRecognizer,
        encoder: any CaptureImageEncoder, repository: any CaptureRepository, keepsFullSize: Bool = true
    ) {
        self.captureState = captureState
        self.filter = filter
        self.recognizer = recognizer
        self.encoder = encoder
        self.repository = repository
        self.keepsFullSize = keepsFullSize
    }

    /// Starts accepting frames and reports each one's outcome to `sink`.
    public func start(_ sink: @escaping @MainActor (CaptureRecordOutcome) -> Void = { _ in }) {
        self.sink = sink
        guard !isActive else { return }
        isActive = true
        generation += 1
        session += 1
        subscription = captureState.onChange { [weak self] _ in self?.generation += 1 }
    }

    /// Stops accepting frames; frames still being read are dropped and not
    /// reported. A frame already being written is deleted again once the
    /// write returns; call ``waitForPending()`` to wait for that.
    public func stop() {
        guard isActive else { return }
        isActive = false
        generation += 1
        subscription?.cancel()
        subscription = nil
        sink = nil
    }

    /// Takes the controller's outcomes (`ScreenCaptureController.start`).
    public func receive(_ outcome: ScreenCaptureOutcome) {
        guard isActive, !captureState.isPaused, case let .captured(frame, sample) = outcome else { return }
        let ticket = Ticket(generation: generation, session: session, blocklist: filter.rules.blocklist)
        let work = Work(recognizer: recognizer, encoder: encoder, keepsFullSize: keepsFullSize)
        nextTaskID += 1
        let id = nextTaskID
        pending[id] = Task { [weak self] in
            let prepared = await work.prepare(frame, during: sample)
            await self?.finish(prepared, ticket: ticket)
            self?.pending[id] = nil
        }
    }

    /// Waits until every frame handed over so far is stored or dropped.
    public func waitForPending() async {
        while let task = pending.values.first {
            await task.value
        }
    }

    private struct Ticket {
        let generation: Int
        let session: Int
        let blocklist: Blocklist
    }

    private func isCurrent(_ ticket: Ticket) -> Bool {
        isActive && !captureState.isPaused && ticket.generation == generation
            && ticket.blocklist == filter.rules.blocklist
    }

    private func finish(_ prepared: Result<PreparedCapture, CaptureRecordDropReason>, ticket: Ticket) async {
        guard isCurrent(ticket) else { return report(.dropped(.superseded), ticket) }
        let images: PreparedCapture
        switch prepared {
        case let .success(value): images = value
        case let .failure(reason): return report(.dropped(reason), ticket)
        }
        guard let capture = filter.capture(images.text, thumbnail: images.thumbnail, fullSize: images.fullSize) else {
            return report(.dropped(.excludedApp), ticket)
        }
        let repository = repository
        guard let stored = await BlockingWork.run(qos: .userInitiated, { try? repository.insert(capture) }) else {
            return report(.dropped(.storageFailed), ticket)
        }
        // A pause, stop or blocklist change while it was written, including
        // while it waited for another database write: undo it.
        guard isCurrent(ticket) else {
            _ = await BlockingWork.run(qos: .userInitiated) { try? repository.deleteCapture(id: stored.id) }
            return report(.dropped(.superseded), ticket)
        }
        report(.stored(stored), ticket)
    }

    private func report(_ outcome: CaptureRecordOutcome, _ ticket: Ticket) {
        guard isActive, ticket.session == session else { return }
        sink?(outcome)
    }
}

/// The text and images read from one frame.
private struct PreparedCapture: Sendable {
    let text: FrameText
    let thumbnail: EncodedImage
    let fullSize: EncodedImage?
}

/// The off-main-actor part of ``CaptureRecorder``: OCR and encoding.
/// `prepare` is a nonisolated `async` method of a non-actor type, so in this
/// package's Swift 6 mode it runs on the global executor, not the caller's
/// main actor. If `NonisolatedNonsendingByDefault` is ever enabled, mark it
/// `@concurrent` to keep the encoding off the main actor.
private struct Work: Sendable {
    let recognizer: FrameTextRecognizer
    let encoder: any CaptureImageEncoder
    let keepsFullSize: Bool

    func prepare(_ frame: CapturedFrame, during sample: ActivitySample) async
        -> Result<PreparedCapture, CaptureRecordDropReason> {
        let text: FrameText
        do {
            text = try await recognizer.recognize(frame, during: sample)
        } catch {
            return .failure(.recognitionFailed)
        }
        do {
            let thumbnail = try encoder.thumbnail(of: frame.image, maxPixelSize: CaptureRecorder.thumbnailMaxPixelSize)
            // An oversized thumbnail is an encoder bug, not a privacy drop.
            guard max(thumbnail.pixelWidth, thumbnail.pixelHeight) <= FilteredCapture.maxThumbnailPixelSize,
                  thumbnail.data.count <= FilteredCapture.maxThumbnailBytes else {
                return .failure(.encodingFailed)
            }
            let fullSize = try keepsFullSize ? encoder.fullSize(of: frame.image) : nil
            return .success(PreparedCapture(text: text, thumbnail: thumbnail, fullSize: fullSize))
        } catch {
            return .failure(.encodingFailed)
        }
    }
}
