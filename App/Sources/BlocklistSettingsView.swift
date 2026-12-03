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
    /// The default waiting for confirmation before it is switched off. The
    /// dialog hangs off the `Form`, not a lazily created row, so it appears
    /// wherever the list is scrolled.
    @State private var pendingOff: PendingDefault?

    var body: some View {
        Form {
            UserEntriesSection(model: model, kind: .app)
            UserEntriesSection(model: model, kind: .site)
            DefaultExclusionsSections(model: model) { pendingOff = $0 }
        }
        .formStyle(.grouped)
        .frame(minHeight: 420, idealHeight: 560, maxHeight: 640)
        .confirmationDialog(
            "Stop excluding this default?",
            isPresented: Binding(get: { pendingOff != nil }, set: { if !$0 { pendingOff = nil } }),
            presenting: pendingOff
        ) { pending in
            Button("Stop Excluding", role: .destructive) {
                if pending.kind == .app {
                    model.setDefaultApp(pending.entry, excluded: false)
                } else {
                    model.setDefaultSite(pending.entry, excluded: false)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(
                pending.kind == .app
                    ? "Window titles, screenshots and time in apps matching \(pending.entry) will be recorded."
                    : "Page titles, addresses, screenshots and time on \(pending.entry) and its subdomains "
                        + "will be recorded."
            )
        }
    }
}

/// A default the user asked to switch off.
struct PendingDefault: Identifiable {
    let entry: String
    let kind: BlocklistEntryKind
    var id: String { entry }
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
    @State private var messageIsProblem = false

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
                Label(message, systemImage: messageIsProblem ? "exclamationmark.triangle" : "info.circle")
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
            show("That app has no bundle ID, so it cannot be excluded.", isProblem: true)
            return
        }
        show(model.addApp(bundleID, isChosenApp: true), clearsField: false)
    }

    private func add() {
        let typed = text
        show(kind == .app ? model.addApp(typed) : model.addSite(typed))
    }

    private func remove(_ entry: String) {
        if kind == .app { model.removeApp(entry) } else { model.removeSite(entry) }
        message = nil
        announce("Removed \(entry).")
    }

    private func show(
        _ result: Result<BlocklistAddition, BlocklistEntryProblem>, clearsField: Bool = true
    ) {
        switch result {
        case let .success(addition):
            if clearsField { text = "" }
            let isDefault = (kind == .app ? DefaultExclusions.allBundleIDPatterns : DefaultExclusions.allDomains)
                .contains(addition.entry)
            var notes = [isDefault ? "Switched the default \(addition.entry) back on." : "Added \(addition.entry)."]
            if let broader = addition.alsoCoveredBy {
                notes.append(
                    "\(broader) already excludes it; it stays excluded if \(broader) is removed or switched off."
                )
            }
            show(notes.joined(separator: " "), isProblem: false)
        case let .failure(problem):
            show(problem.message(for: kind), isProblem: true)
        }
    }

    private func show(_ text: String, isProblem: Bool) {
        message = text
        messageIsProblem = isProblem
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
                    Label("Not a valid entry, so it is ignored. Remove it, then add a corrected entry.",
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
/// asks first (`requestOff`), because activity there is then recorded.
private struct DefaultExclusionsSections: View {
    let model: BlocklistSettingsModel
    let requestOff: (PendingDefault) -> Void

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
    }

    private func toggle(_ entry: String, kind: BlocklistEntryKind) -> some View {
        let isOn = kind == .app ? model.isDefaultAppEnabled(entry) : model.isDefaultSiteEnabled(entry)
        let spokenName = kind == .app ? EntryLabel.appName(for: entry) ?? entry : entry
        return Toggle(isOn: Binding(
            get: { isOn },
            set: { excluded in
                if !excluded {
                    requestOff(PendingDefault(entry: entry, kind: kind))
                } else if kind == .app {
                    model.setDefaultApp(entry, excluded: true)
                } else {
                    model.setDefaultSite(entry, excluded: true)
                }
            }
        )) {
            EntryLabel(entry: entry, kind: kind)
        }
        .accessibilityLabel("Exclude \(spokenName)")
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
