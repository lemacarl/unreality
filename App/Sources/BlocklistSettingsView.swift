import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UnrealityCore

/// The Exclusions tab (#42): the user's own excluded apps and sites, and the
/// default exclusions, each of which can be switched off. Every change goes
/// through `BlocklistSettingsModel`, which applies it to the privacy filter
/// at once and saves it.
struct BlocklistSettingsTab: View {
    let model: BlocklistSettingsModel

    var body: some View {
        Form {
            UserEntriesSection(model: model, kind: .app)
            UserEntriesSection(model: model, kind: .site)
            DefaultExclusionsSections(model: model)
        }
        .formStyle(.grouped)
    }
}

enum BlocklistEntryKind {
    case app, site

    var header: String { self == .app ? "Your excluded apps" : "Your excluded sites" }
    var placeholder: String { self == .app ? "Bundle ID, such as com.example.app" : "Domain, such as example.com" }
    var empty: String { self == .app ? "No apps added." : "No sites added." }
    var footer: String {
        self == .app
            ? "Nothing is recorded while an excluded app is in front: no window titles, screenshots or time. "
                + "End a bundle ID with .* to exclude every app under it."
            : "A site excludes its subdomains too. Browsers are checked by the address of the active tab."
    }
}

/// The user's own apps or sites: a list with remove buttons and a field to
/// add one. Refused entries show why, and VoiceOver announces it.
private struct UserEntriesSection: View {
    let model: BlocklistSettingsModel
    let kind: BlocklistEntryKind
    @State private var text = ""
    @State private var message: String?

    private var entries: [String] { kind == .app ? model.blocklist.apps : model.blocklist.sites }

    var body: some View {
        Section {
            if entries.isEmpty {
                Text(kind.empty).foregroundStyle(.secondary)
            }
            ForEach(entries, id: \.self) { entry in
                EntryRow(entry: entry, kind: kind) { remove(entry) }
            }
            HStack {
                TextField(kind.placeholder, text: $text)
                    .labelsHidden()
                    .accessibilityLabel(kind == .app ? "Bundle ID to exclude" : "Site to exclude")
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if kind == .app {
                    Button("Choose App…", action: chooseApp)
                }
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(kind.header)
        } footer: {
            Text(kind.footer).foregroundStyle(.secondary)
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications", directoryHint: .isDirectory)
        panel.prompt = "Exclude"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else {
            show("That app has no bundle ID, so it cannot be excluded.")
            return
        }
        show(model.addApp(bundleID, isChosenApp: true), typed: bundleID)
    }

    private func add() {
        let typed = text
        show(kind == .app ? model.addApp(typed) : model.addSite(typed), typed: typed)
    }

    private func remove(_ entry: String) {
        if kind == .app { model.removeApp(entry) } else { model.removeSite(entry) }
        message = nil
    }

    private func show(_ result: Result<BlocklistAddition, BlocklistEntryProblem>, typed: String) {
        switch result {
        case let .success(addition):
            text = ""
            let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            var notes: [String] = []
            if addition.entry != trimmed { notes.append("Added as \(addition.entry).") }
            if let broader = addition.alsoCoveredBy {
                notes.append("\(broader) already excludes it; it stays excluded if \(broader) is switched off.")
            }
            message = notes.isEmpty ? nil : notes.joined(separator: " ")
            if let message { announce(message) }
        case let .failure(problem):
            show(problem.message(for: kind))
        }
    }

    private func show(_ text: String) {
        message = text
        announce(text)
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

private struct EntryRow: View {
    let entry: String
    let kind: BlocklistEntryKind
    let remove: () -> Void

    private var isValid: Bool {
        kind == .app ? BlocklistEntryValidation.isValidApp(entry) : BlocklistEntryValidation.isValidSite(entry)
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                EntryLabel(entry: entry, kind: kind)
                if !isValid {
                    Label("Not a valid entry, so it is ignored. Remove it and add it again.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(action: remove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove \(entry)")
            .accessibilityLabel("Remove \(entry)")
        }
    }
}

/// The entry, with the installed app's name for an exact bundle ID.
private struct EntryLabel: View {
    let entry: String
    let kind: BlocklistEntryKind

    var body: some View {
        if kind == .app, let name = Self.appName(for: entry) {
            LabeledContent(name) { Text(entry).font(.callout.monospaced()).foregroundStyle(.secondary) }
        } else {
            Text(entry).font(.body.monospaced())
        }
    }

    static func appName(for bundleID: String) -> String? {
        guard !bundleID.hasSuffix(".*"),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return FileManager.default.displayName(atPath: url.path(percentEncoded: false))
            .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
    }
}

/// The default exclusions by category, each with a switch. Switching one off
/// asks first, because activity there is then recorded.
private struct DefaultExclusionsSections: View {
    let model: BlocklistSettingsModel
    @State private var pendingOff: PendingDefault?

    struct PendingDefault: Identifiable {
        let entry: String
        let kind: BlocklistEntryKind
        var id: String { entry }
    }

    var body: some View {
        ForEach(DefaultExclusions.categories) { category in
            Section(category.name) {
                ForEach(category.apps, id: \.self) { toggle($0, kind: .app) }
                ForEach(category.sites, id: \.self) { toggle($0, kind: .site) }
            }
        }
        Section {
            Button("Restore Defaults") { model.restoreDefaults() }
                .disabled(!model.hasDisabledDefaults)
        } footer: {
            Text(
                "Defaults are best effort: add your own bank's app and site. "
                    + "Switching a default off does not change anything recorded before."
            )
                .foregroundStyle(.secondary)
        }
        .confirmationDialog(
            "Stop excluding \(pendingOff?.entry ?? "")?",
            isPresented: Binding(get: { pendingOff != nil }, set: { if !$0 { pendingOff = nil } }),
            presenting: pendingOff
        ) { pending in
            Button("Stop Excluding", role: .destructive) {
                setDefault(pending.entry, kind: pending.kind, excluded: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(
                pending.kind == .app
                    ? "Window titles, screenshots and time in this app will be recorded."
                    : "Page titles, addresses, screenshots and time on this site will be recorded."
            )
        }
    }

    private func toggle(_ entry: String, kind: BlocklistEntryKind) -> some View {
        let isOn = kind == .app ? model.isDefaultAppEnabled(entry) : model.isDefaultSiteEnabled(entry)
        return Toggle(isOn: Binding(
            get: { isOn },
            set: { excluded in
                if excluded {
                    setDefault(entry, kind: kind, excluded: true)
                } else {
                    pendingOff = PendingDefault(entry: entry, kind: kind)
                }
            }
        )) {
            EntryLabel(entry: entry, kind: kind)
        }
        .accessibilityLabel("Exclude \(entry)")
    }

    private func setDefault(_ entry: String, kind: BlocklistEntryKind, excluded: Bool) {
        if kind == .app {
            model.setDefaultApp(entry, excluded: excluded)
        } else {
            model.setDefaultSite(entry, excluded: excluded)
        }
    }
}

extension BlocklistEntryProblem {
    func message(for kind: BlocklistEntryKind) -> String {
        switch self {
        case .empty:
            kind == .app ? "Enter a bundle ID." : "Enter a domain."
        case .tooLong:
            "That entry is too long."
        case .invalidApp:
            "Not a bundle ID. Enter one such as com.example.app or com.example.*, or choose the app."
        case .invalidSite:
            "Not a domain that can be checked. Enter one such as example.com, "
                + "without spaces, ports or full-width characters."
        case let .alreadyExcluded(entry):
            "\(entry) is already listed."
        case .tooMany:
            "The list is full. Remove an entry first."
        }
    }
}
