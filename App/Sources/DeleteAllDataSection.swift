import SwiftUI
import UnrealityCore

/// Settings > Privacy: delete everything recorded (#43), after a
/// confirmation. Settings and exclusions are kept.
struct DeleteAllDataSection: View {
    /// `nil` when the database could not be opened.
    let model: DeleteAllDataModel?
    /// An export is running (#162): it holds a read of everything, so the
    /// delete waits until it finishes; delete-all is unavailable meanwhile.
    var isExporting = false
    @State private var isConfirming = false

    var body: some View {
        Section {
            Button("Delete All Data…", role: .destructive) { isConfirming = true }
                .disabled(model == nil || model?.state == .deleting || isExporting)
                .onChange(of: status) { _, new in
                    if let new { AccessibilityNotification.Announcement(new).post() }
                }
                .confirmationDialog(
                    "Delete all recorded data?", isPresented: $isConfirming, titleVisibility: .visible
                ) {
                    Button("Delete All Data", role: .destructive) {
                        guard let model else { return }
                        Task { await model.deleteAll() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(Self.confirmation)
                }
            if let status {
                Text(status)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Delete data")
        } footer: {
            Text(
                "Deletes all activity, screenshots (thumbnails, text and full-size images) and camera checks "
                    + "stored on this Mac. Your settings and exclusions are kept. "
                    + "Copies in Time Machine backups or APFS snapshots, and files you exported, are not affected."
            )
                .foregroundStyle(.secondary)
        }
    }

    static let confirmation = "Capture stops while everything Unreality recorded is deleted: "
        + "activity, window titles and website addresses, screenshots and their text, and camera checks. "
        + "This cannot be undone. Your settings and exclusions are kept. "
        + "Copies in Time Machine backups and APFS snapshots, and files you exported, are not deleted. "
        + "Capture starts again afterwards if it was on."

    private var status: String? {
        guard let model else {
            return "Delete All Data is unavailable because the database could not be opened. To remove "
                + "everything by hand, quit Unreality and delete ~/Library/Application Support/com.lemacarl.unreality."
        }
        switch model.state {
        case .idle:
            return nil
        case .deleting:
            return "Deleting…"
        case .deleted(cleanupPending: false):
            return "All recorded data was deleted. Capture continues if it was on."
        case .deleted(cleanupPending: true):
            return "All recorded data was deleted. Leftover copies in the database's log file are removed "
                + "at the next cleanup that can run (retried every 15 minutes while capture runs, and at launch)."
        case .failed:
            return "Deleting failed, and some data may remain. Try again."
        }
    }
}
