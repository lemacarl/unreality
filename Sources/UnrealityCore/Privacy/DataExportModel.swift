import Foundation
import Observation

/// Where an export (#162) is. Holds counts only, never exported data or
/// the destination.
public enum DataExportState: Sendable, Equatable {
    case idle
    case exporting
    case exported(DataExportResult)
    /// Something already exists where a CSV folder was to be created.
    case destinationExists
    /// The destination is inside Unreality's own data folder.
    case refusedDestination
    /// Delete All Data was running, so nothing was exported.
    case blocked
    /// The export failed; nothing it created was left behind.
    case failed
}

/// Export (#162), for Settings > Privacy: runs the export off the main
/// actor and publishes its state. Capture keeps running: the export reads
/// one consistent snapshot. Logs nothing.
@MainActor
@Observable
public final class DataExportModel {
    public private(set) var state: DataExportState = .idle

    /// Returns true while something else must finish first (delete-all,
    /// #43: an export then could write data the user just deleted). A
    /// request then ends in ``DataExportState/blocked``. Set by the app.
    @ObservationIgnored public var isBlocked: @MainActor () -> Bool = { false }

    @ObservationIgnored private let export: @Sendable (DataExportFormat, URL) throws -> DataExportResult

    /// - Parameter export: the export itself, run off the main actor; the
    ///   app passes `DatabaseManager.exportData(as:to:exportedAt:)` with the
    ///   current date.
    public init(export: @escaping @Sendable (DataExportFormat, URL) throws -> DataExportResult) {
        self.export = export
    }

    /// Exports to `destination`. Does nothing while an export is under way;
    /// ends in ``DataExportState/blocked`` while ``isBlocked`` returns true.
    public func export(_ format: DataExportFormat, to destination: URL) async {
        guard state != .exporting else { return }
        guard !isBlocked() else {
            state = .blocked
            return
        }
        state = .exporting
        let export = export
        let result = await Task.detached(priority: .userInitiated) {
            Result { try export(format, destination) }
        }.value
        switch result {
        case let .success(counts):
            state = .exported(counts)
        case .failure(let error as POSIXError) where error.code == .EEXIST:
            state = .destinationExists
        case .failure(let error as CocoaError) where error.code == .fileWriteNoPermission:
            state = .refusedDestination
        case .failure:
            state = .failed
        }
    }
}
