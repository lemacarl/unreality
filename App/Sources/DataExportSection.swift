import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UnrealityCore

/// Settings > Privacy: export everything stored (#162) to a file or folder
/// the user chooses in a save panel. Images are never exported.
struct DataExportSection: View {
    /// `nil` when the database could not be opened.
    let model: DataExportModel?
    /// Delete-all is running (#43): exporting meanwhile is unavailable.
    var isDeleting = false

    var body: some View {
        Section {
            HStack {
                Button("Export as JSON…") { choose(.json) }
                Button("Export as CSV…") { choose(.csv) }
            }
            .disabled(model == nil || model?.state == .exporting || isDeleting)
            .onChange(of: status) { _, new in
                if let new { AccessibilityNotification.Announcement(new).post() }
            }
            if let status {
                Text(status)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Export data")
        } footer: {
            Text(
                "Exports everything stored on this Mac: activity with window titles and website addresses, "
                    + "screenshot text, camera checks and summaries. No images are exported. "
                    + "JSON is one file; CSV is a new folder with one file per table. "
                    + "The exported copy is yours to keep safe: retention and Delete All Data do not reach it."
            )
                .foregroundStyle(.secondary)
        }
    }

    private func choose(_ format: DataExportFormat) {
        guard let model else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        let name = "Unreality Export \(Date.now.formatted(.iso8601.year().month().day()))"
        switch format {
        case .json:
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = name + ".json"
        case .csv:
            panel.message = "A new folder with this name is created, holding one CSV file per table."
            panel.nameFieldStringValue = name
        }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await model.export(format, to: url) }
        }
    }

    private var status: String? {
        guard let model else {
            return "Export is unavailable because the database could not be opened."
        }
        switch model.state {
        case .idle:
            return nil
        case .exporting:
            return "Exporting…"
        case let .exported(result):
            return "Exported \(result.rows) \(result.rows == 1 ? "row" : "rows") from \(result.tables) tables."
        case .destinationExists:
            return "Something with that name already exists. Export again and choose a new name."
        case .failed:
            return "Exporting failed. Nothing was written. Try again or choose another place."
        }
    }
}
