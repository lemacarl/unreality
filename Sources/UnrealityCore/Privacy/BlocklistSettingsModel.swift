import Foundation
import Observation

/// Why the settings UI refused a blocklist entry.
public enum BlocklistEntryProblem: Error, Sendable, Equatable {
    case empty
    /// Longer than ``UserBlocklist/maxEntryLength``.
    case tooLong
    /// Not a bundle ID (`com.example.app`) or prefix pattern (`com.example.*`).
    case invalidApp
    /// ``Blocklist`` cannot read it as a domain, so it would be ignored (for
    /// example a fullwidth `：` or `／`, or a single label such as `com`).
    case invalidSite
    /// The same entry is already listed (one of the user's own, or a default
    /// that is switched on); the associated value is that entry. An entry a
    /// broader one merely covers is added (see ``BlocklistAddition``).
    case alreadyExcluded(String)
    /// The list already holds ``UserBlocklist/maxEntries`` entries.
    case tooMany
}

/// Checks text typed into the settings UI before it becomes a blocklist
/// entry, so an entry ``Blocklist`` would silently ignore is refused
/// visibly instead (#94).
public enum BlocklistEntryValidation {
    /// A bundle ID such as `com.example.app`, or a prefix pattern such as
    /// `com.example.*`: at least two dot-separated parts of ASCII letters,
    /// digits, `-` and `_`. Returns the trimmed entry.
    public static func app(_ text: String) -> Result<String, BlocklistEntryProblem> {
        let entry = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.isEmpty else { return .failure(.empty) }
        guard entry.count <= UserBlocklist.maxEntryLength else { return .failure(.tooLong) }
        let identifier = entry.hasSuffix(".*") ? entry.dropLast(2) : Substring(entry)
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              parts.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(isBundleIDCharacter) })
        else { return .failure(.invalidApp) }
        return .success(entry)
    }

    /// A domain, or a URL whose host is taken (`https://www.example.com/x`
    /// is `www.example.com`). Returns the canonical form ``Blocklist``
    /// compares (lowercase, internationalised names as punycode).
    public static func site(_ text: String) -> Result<String, BlocklistEntryProblem> {
        let entry = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.isEmpty else { return .failure(.empty) }
        // A pasted URL can be long while its host is short; the stored host is checked below.
        guard entry.count <= maxPastedURLLength else { return .failure(.tooLong) }
        guard let domain = Blocklist(domains: [entry]).domains.first else { return .failure(.invalidSite) }
        guard domain.count <= UserBlocklist.maxEntryLength else { return .failure(.tooLong) }
        return .success(domain)
    }

    /// The bundle ID of an app the user picked: anything ``Blocklist``
    /// reads as an exact ID (non-empty, no `*`), since real apps can have
    /// IDs the typed form refuses (one part, spaces). Returns it trimmed.
    public static func chosenApp(_ bundleID: String) -> Result<String, BlocklistEntryProblem> {
        let entry = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.isEmpty else { return .failure(.empty) }
        guard entry.count <= UserBlocklist.maxEntryLength else { return .failure(.tooLong) }
        guard !entry.contains("*") else { return .failure(.invalidApp) }
        return .success(entry)
    }

    /// Whether ``Blocklist`` applies a stored app entry: an exact ID without
    /// `*`, or a `.*` pattern whose prefix has none (also hand-edited ones
    /// the typed form refuses, such as `foo.*`).
    public static func isValidApp(_ entry: String) -> Bool {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = trimmed.hasSuffix(".*") ? String(trimmed.dropLast(2)) : trimmed
        return !identifier.isEmpty && !identifier.contains("*")
    }

    public static func isValidSite(_ entry: String) -> Bool {
        if case .success = site(entry) { return true }
        return false
    }

    /// Longest text accepted as a site before its host is taken.
    static let maxPastedURLLength = 2048

    private static func isBundleIDCharacter(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        return scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "-" || scalar == "_"
    }
}

/// View model for the blocklist settings (#42). Every change is applied to
/// the app's single ``PrivacyFilter`` at once, before it is saved, so it
/// takes effect on the next sample, capture tick or stored event.
@MainActor
@Observable
public final class BlocklistSettingsModel {
    /// The user's changes, as stored.
    public private(set) var blocklist: UserBlocklist
    @ObservationIgnored private let store: any BlocklistStore
    @ObservationIgnored private let filter: PrivacyFilter

    /// Loads the stored blocklist and applies it to `filter` immediately.
    /// The stored list reaches the filter only here, so the app must create
    /// this model at launch, before anything samples or captures, never
    /// lazily when the settings window opens.
    public init(store: any BlocklistStore, filter: PrivacyFilter) {
        self.store = store
        self.filter = filter
        blocklist = store.load()
        filter.rules.blocklist = blocklist.effectiveBlocklist
    }

    /// Adds an app: typed (`isChosenApp` false, a bundle ID or `.*`
    /// pattern) or the bundle ID of an app the user picked. Typing a default
    /// that is switched off switches it back on. An entry a broader one
    /// covers is still stored, so it stays excluded if that one goes.
    public func addApp(_ text: String, isChosenApp: Bool = false) -> Result<BlocklistAddition, BlocklistEntryProblem> {
        let validated = isChosenApp ? BlocklistEntryValidation.chosenApp(text) : BlocklistEntryValidation.app(text)
        guard case let .success(entry) = validated else { return validated.map { BlocklistAddition(entry: $0) } }
        let key = entry.lowercased()
        if let disabled = blocklist.disabledDefaultApps.first(where: { $0.lowercased() == key }) {
            update { $0.disabledDefaultApps.remove(disabled) }
            return .success(BlocklistAddition(entry: disabled))
        }
        if let same = activeApps.first(where: { $0.lowercased() == key }) { return .failure(.alreadyExcluded(same)) }
        guard blocklist.apps.count < UserBlocklist.maxEntries else { return .failure(.tooMany) }
        let covering = coveringApp(entry)
        update { $0.apps.append(entry) }
        return .success(BlocklistAddition(entry: entry, alsoCoveredBy: covering))
    }

    /// Adds a site, stored in canonical form. Typing a default that is
    /// switched off switches it back on. An entry a broader one covers is
    /// still stored, so it stays excluded if that one goes.
    public func addSite(_ text: String) -> Result<BlocklistAddition, BlocklistEntryProblem> {
        let validated = BlocklistEntryValidation.site(text)
        guard case let .success(entry) = validated else { return validated.map { BlocklistAddition(entry: $0) } }
        if blocklist.disabledDefaultSites.contains(entry) {
            update { $0.disabledDefaultSites.remove(entry) }
            return .success(BlocklistAddition(entry: entry))
        }
        if activeSites.contains(entry) { return .failure(.alreadyExcluded(entry)) }
        guard blocklist.sites.count < UserBlocklist.maxEntries else { return .failure(.tooMany) }
        let covering = activeSites.first { Blocklist(domains: [$0]).excludes(host: entry) }
        update { $0.sites.append(entry) }
        return .success(BlocklistAddition(entry: entry, alsoCoveredBy: covering))
    }

    public func removeApp(_ entry: String) {
        update { $0.apps.removeAll { $0 == entry } }
    }

    public func removeSite(_ entry: String) {
        update { $0.sites.removeAll { $0 == entry } }
    }

    /// Whether the default app `pattern` is switched on.
    public func isDefaultAppEnabled(_ pattern: String) -> Bool {
        !blocklist.disabledDefaultApps.contains(pattern)
    }

    /// Whether the default site `domain` is switched on.
    public func isDefaultSiteEnabled(_ domain: String) -> Bool {
        !blocklist.disabledDefaultSites.contains(domain)
    }

    /// Switches a default app on or off. Ignores anything not a default.
    public func setDefaultApp(_ pattern: String, excluded: Bool) {
        guard DefaultExclusions.allBundleIDPatterns.contains(pattern) else { return }
        update {
            if excluded { $0.disabledDefaultApps.remove(pattern) } else { $0.disabledDefaultApps.insert(pattern) }
        }
    }

    /// Switches a default site on or off. Ignores anything not a default.
    public func setDefaultSite(_ domain: String, excluded: Bool) {
        guard DefaultExclusions.allDomains.contains(domain) else { return }
        update {
            if excluded { $0.disabledDefaultSites.remove(domain) } else { $0.disabledDefaultSites.insert(domain) }
        }
    }

    /// Whether any default is switched off.
    public var hasDisabledDefaults: Bool {
        !blocklist.disabledDefaultApps.isEmpty || !blocklist.disabledDefaultSites.isEmpty
    }

    /// Switches every default back on; the user's own entries stay.
    public func restoreDefaults() {
        update {
            $0.disabledDefaultApps = []
            $0.disabledDefaultSites = []
        }
    }

    private var activeApps: [String] {
        DefaultExclusions.allBundleIDPatterns.filter(isDefaultAppEnabled) + blocklist.apps
    }

    private var activeSites: [String] {
        DefaultExclusions.allDomains.filter(isDefaultSiteEnabled) + blocklist.sites
    }

    /// An active prefix pattern that already covers `entry`.
    private func coveringApp(_ entry: String) -> String? {
        let isPattern = entry.hasSuffix(".*")
        let identifier = isPattern ? String(entry.dropLast(2)) : entry
        return activeApps.first { active in
            guard active.hasSuffix(".*") || !isPattern else { return false }
            return Blocklist(bundleIDPatterns: [active]).excludes(bundleID: identifier)
        }
    }

    private func update(_ change: (inout UserBlocklist) -> Void) {
        var changed = blocklist
        change(&changed)
        guard changed != blocklist else { return }
        blocklist = changed
        // Apply before saving: the filter is what keeps data out.
        filter.rules.blocklist = changed.effectiveBlocklist
        store.save(changed)
    }
}

/// An entry the blocklist settings added.
public struct BlocklistAddition: Sendable, Equatable {
    /// The entry as stored (a default switched back on, or the user's own).
    public let entry: String
    /// An active, broader entry that already excluded it, if any.
    public let alsoCoveredBy: String?

    public init(entry: String, alsoCoveredBy: String? = nil) {
        self.entry = entry
        self.alsoCoveredBy = alsoCoveredBy
    }
}

/// A group of default exclusions, for showing them in settings.
public struct DefaultExclusionCategory: Sendable, Identifiable {
    public let name: String
    public let apps: [String]
    public let sites: [String]
    public var id: String { name }
}

extension DefaultExclusions {
    /// Every default, once, grouped as in docs/PRIVACY.md.
    public static let categories = [
        DefaultExclusionCategory(name: "Password managers", apps: passwordManagerApps, sites: passwordManagerSites),
        DefaultExclusionCategory(name: "Messaging", apps: messagingApps, sites: messagingSites),
        DefaultExclusionCategory(name: "Mail", apps: mailApps, sites: mailSites),
        DefaultExclusionCategory(name: "Banking and payments", apps: [], sites: bankingSites)
    ]
}
