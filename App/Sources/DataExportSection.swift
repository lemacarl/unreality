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
        let day = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let name = "Unreality Export \(day)"
        switch format {
        case .json:
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = name + ".json"
        case .csv:
            panel.message = "A new folder with this name is created, holding one CSV file per table. "
                + "An existing file or folder is never replaced."
            panel.nameFieldStringValue = name
        }
        let finish = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            // The model re-checks that no delete started meanwhile.
            Task { @MainActor in await model.export(format, to: url) }
        }
        // A sheet keeps the Settings window (and Delete All Data) blocked
        // while the panel is open.
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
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
            let rows = result.rows == 1 ? "1 row" : "\(result.rows) rows"
            let tables = result.tables == 1 ? "1 table" : "\(result.tables) tables"
            return "Exported \(rows) from \(tables)."
        case .destinationExists:
            return "Something with that name already exists. Export again and choose a new name."
        case .refusedDestination:
            return "Choose a place outside Unreality's own data folder."
        case .blocked:
            return "Nothing was exported because Delete All Data was running. "
                + "Try again when it has finished."
        case .failed:
            return "Exporting failed. Nothing was written. Try again or choose another place."
        }
    }
}
