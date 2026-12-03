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

    @ObservationIgnored private let export: @Sendable (DataExportFormat, URL) throws -> DataExportResult

    /// - Parameter export: the export itself, run off the main actor; the
    ///   app passes `DatabaseManager.exportData(as:to:exportedAt:)` with the
    ///   current date.
    public init(export: @escaping @Sendable (DataExportFormat, URL) throws -> DataExportResult) {
        self.export = export
    }

    /// Exports to `destination`. Does nothing while an export is under way.
    public func export(_ format: DataExportFormat, to destination: URL) async {
        guard state != .exporting else { return }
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
        case .failure:
            state = .failed
        }
    }
}
