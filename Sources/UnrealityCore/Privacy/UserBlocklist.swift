import Foundation

/// The user's changes to the blocklist (#42): apps and sites added on top of
/// ``DefaultExclusions``, and defaults switched off. Non-secret
/// configuration, persisted by a ``BlocklistStore``.
///
/// Entries are kept as the settings UI accepted them (see
/// ``BlocklistEntryValidation``). The privacy filter applies
/// ``effectiveBlocklist``; ``Blocklist`` ignores anything it cannot read.
public struct UserBlocklist: Sendable, Equatable {
    /// Bundle ID patterns the user added, in the order added.
    public var apps: [String]
    /// Domains the user added, in canonical form, in the order added.
    public var sites: [String]
    /// Entries of ``DefaultExclusions/allBundleIDPatterns`` the user switched off.
    public var disabledDefaultApps: Set<String>
    /// Entries of ``DefaultExclusions/allDomains`` the user switched off.
    public var disabledDefaultSites: Set<String>

    public static let empty = UserBlocklist()

    /// Most entries kept per list; more are dropped when read.
    public static let maxEntries = 500
    /// Longest entry kept, in characters; longer ones are dropped when read.
    public static let maxEntryLength = 255

    public init(
        apps: [String] = [],
        sites: [String] = [],
        disabledDefaultApps: Set<String> = [],
        disabledDefaultSites: Set<String> = []
    ) {
        self.apps = apps
        self.sites = sites
        self.disabledDefaultApps = disabledDefaultApps
        self.disabledDefaultSites = disabledDefaultSites
    }

    /// What the privacy filter applies: the defaults still switched on, plus
    /// the user's own entries.
    public var effectiveBlocklist: Blocklist {
        let defaultApps = DefaultExclusions.allBundleIDPatterns.filter { !disabledDefaultApps.contains($0) }
        let defaultSites = DefaultExclusions.allDomains.filter { !disabledDefaultSites.contains($0) }
        return Blocklist(bundleIDPatterns: defaultApps + apps, domains: defaultSites + sites)
    }
}

// MARK: - Property list form

extension UserBlocklist {
    private enum Field {
        static let version = "version"
        static let apps = "apps"
        static let sites = "sites"
        static let disabledDefaultApps = "disabledDefaultApps"
        static let disabledDefaultSites = "disabledDefaultSites"
    }

    /// The stored format's version. A reader that finds a higher one keeps
    /// the user's entries it can parse and switches no default off.
    public static let formatVersion = 1

    /// Stored as one dictionary of string arrays, so a write is atomic and
    /// `defaults read` shows it as text.
    public var propertyList: [String: Any] {
        [
            Field.version: Self.formatVersion,
            Field.apps: apps,
            Field.sites: sites,
            Field.disabledDefaultApps: disabledDefaultApps.sorted(),
            Field.disabledDefaultSites: disabledDefaultSites.sorted()
        ]
    }

    /// Reads what ``propertyList`` wrote, leniently: a missing or malformed
    /// value reads as empty, non-string, empty, over-long and duplicate
    /// entries are dropped, each list keeps at most ``maxEntries``, and a
    /// switched-off default that is no longer a default is forgotten (so a
    /// default that comes back later applies again). A value written by a
    /// newer format (`version` above 1) keeps its user entries but switches
    /// no default off: fail closed on what this version cannot interpret.
    public init(propertyList: Any?) {
        let dictionary = propertyList as? [String: Any] ?? [:]
        let isNewerFormat = (dictionary[Field.version] as? Int ?? 1) > Self.formatVersion
        func strings(_ field: String) -> [String] {
            var seen = Set<String>()
            let values = (dictionary[field] as? [Any] ?? []).compactMap { $0 as? String }.filter {
                !$0.isEmpty && $0.count <= Self.maxEntryLength && seen.insert($0.lowercased()).inserted
            }
            return Array(values.prefix(Self.maxEntries))
        }
        self.init(
            apps: strings(Field.apps),
            sites: strings(Field.sites),
            disabledDefaultApps: isNewerFormat ? [] : Set(strings(Field.disabledDefaultApps))
                .intersection(DefaultExclusions.allBundleIDPatterns),
            disabledDefaultSites: isNewerFormat ? [] : Set(strings(Field.disabledDefaultSites))
                .intersection(DefaultExclusions.allDomains)
        )
    }
}

// MARK: - Store

/// Persists the ``UserBlocklist``. The real implementation is
/// `UserDefaultsBlocklistStore` in UnrealityPlatform (key ``storageName``);
/// tests use ``InMemoryBlocklistStore``.
public protocol BlocklistStore: Sendable {
    /// The stored blocklist; ``UserBlocklist/empty`` when nothing is stored.
    func load() -> UserBlocklist
    func save(_ blocklist: UserBlocklist)
}

extension UserBlocklist {
    /// Storage name, in the settings namespace (see ``AppSettings/namespace``).
    public static let storageName = AppSettings.namespace + "blocklist"
}

/// In-memory ``BlocklistStore`` for tests and previews. Stores the property
/// list form, so reads go through the same validation as the real store.
public final class InMemoryBlocklistStore: BlocklistStore, @unchecked Sendable {
    // @unchecked: all mutable state is guarded by `lock`. The stored object
    // is a property list (or, from `setRawObject`, test data that is never
    // mutated after it is set).
    private let lock = NSLock()
    private var stored: Any?
    private var saves = 0

    public init() {}

    /// Stores a raw object, to simulate what another version (or a user
    /// editing defaults) left behind.
    public func setRawObject(_ object: Any?) {
        lock.withLock { stored = object }
    }

    /// How many times ``save(_:)`` was called.
    public var saveCount: Int { lock.withLock { saves } }

    public func load() -> UserBlocklist {
        UserBlocklist(propertyList: lock.withLock { stored })
    }

    public func save(_ blocklist: UserBlocklist) {
        let object = blocklist.propertyList
        lock.withLock {
            stored = object
            saves += 1
        }
    }
}

// MARK: - Redacted descriptions

/// The user's entries are private too (they can name a bank or a private
/// app): `print`, interpolation, `dump` and the debugger show counts only.
extension UserBlocklist: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "UserBlocklist(apps: \(apps.count), sites: \(sites.count), "
            + "disabledDefaultApps: \(disabledDefaultApps.count), disabledDefaultSites: \(disabledDefaultSites.count))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: [
            "apps": apps.count, "sites": sites.count,
            "disabledDefaultApps": disabledDefaultApps.count, "disabledDefaultSites": disabledDefaultSites.count
        ])
    }
}
