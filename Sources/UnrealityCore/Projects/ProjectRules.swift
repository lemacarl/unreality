import Foundation

/// A project's row id in storage.
public typealias ProjectID = Int64

/// Where an activity's time goes (#37): to a project, or to the unassigned
/// bucket when no rule matches. Idle time is in neither.
public enum ProjectBucket: Sendable, Hashable {
    case project(ProjectID)
    case unassigned
}

/// One rule mapping activity to a project (#37). Each condition that is set
/// must match (and at least one must be set); a rule with an invalid
/// condition never matches, so a typo cannot pull in unrelated time.
///
/// - `app`: a bundle ID pattern, with the ``Blocklist`` syntax (`com.example.app`,
///   or `com.example.*` for the prefix and everything under it), matched
///   against the frontmost app (the browser, for web activity).
/// - `site`: a domain, matching it and its subdomains, optionally followed by
///   a path that the page's path must equal or continue with `/`
///   (`github.com/lemacarl/unreality` matches `github.com/lemacarl/unreality/pulls`,
///   not `github.com/lemacarl/unreality-site`). Domains use the ``Blocklist``
///   canonical form; the path is compared without case. A rule with a site
///   matches only activity with a URL.
/// - `titleContains`: text the window title must contain, ignoring case,
///   diacritics and spaces around the text. Editors show the file and project or folder name in the
///   title (rarely the full path), so this is how a project's files are
///   matched; pair it with `app`, since a short name also matches browser
///   tabs and mail subjects.
///
/// Only what is stored can match: a browser whose site reading is off keeps
/// no URL or title, and with host-only URLs a site rule with a path no
/// longer matches new activity. `localhost` and other single-label hosts
/// are not valid sites, and ports are ignored.
public struct ProjectRule: Sendable, Equatable {
    public var projectID: ProjectID
    public var app: String?
    public var site: String?
    public var titleContains: String?

    public init(projectID: ProjectID, app: String? = nil, site: String? = nil, titleContains: String? = nil) {
        self.projectID = projectID
        self.app = app
        self.site = site
        self.titleContains = titleContains
    }
}

/// Ordered project rules, ready to match. The first rule that matches wins,
/// so list specific rules before broad ones. Rules with a ``ProjectRule/problem``
/// are skipped.
public struct ProjectRuleSet: Sendable {
    private let compiled: [CompiledRule]

    public static let empty = ProjectRuleSet([])

    public init(_ rules: [ProjectRule]) {
        compiled = rules.compactMap { try? CompiledRule.compile($0).get() }
    }

    /// The bucket for `event`; `nil` for idle time, which no project owns.
    public func bucket(for event: ActivityEvent) -> ProjectBucket? {
        guard event.kind != .idle else { return nil }
        return compiled.first { $0.matches(event) }.map { ProjectBucket.project($0.projectID) } ?? .unassigned
    }
}

/// Why a ``ProjectRule`` can never match, for the editing UI.
public enum ProjectRuleProblem: Error, Sendable, Equatable {
    /// No condition is set (blank text counts as unset).
    case noCondition
    /// `app` is not a valid bundle ID pattern (a `*` other than a final `.*`).
    case invalidApp
    /// `site` has no valid domain (a single label such as `localhost` or
    /// `com`, a `*` other than a leading `*.`, or not a host at all).
    case invalidSite
}

extension ProjectRule {
    /// Why this rule can never match; `nil` when it is valid.
    public var problem: ProjectRuleProblem? {
        switch CompiledRule.compile(self) {
        case .success: nil
        case let .failure(problem): problem
        }
    }
}

/// A rule with its conditions parsed once.
private struct CompiledRule: Sendable {
    let projectID: ProjectID
    let app: Blocklist?
    let site: SitePattern?
    let title: String?

    static func compile(_ rule: ProjectRule) -> Result<CompiledRule, ProjectRuleProblem> {
        func trimmed(_ value: String?) -> String? {
            let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        let appText = trimmed(rule.app), siteText = trimmed(rule.site), title = trimmed(rule.titleContains)
        guard appText != nil || siteText != nil || title != nil else { return .failure(.noCondition) }
        var app: Blocklist?
        if let appText {
            // A Blocklist with one pattern is the matcher; an invalid pattern
            // leaves it empty.
            let pattern = Blocklist(bundleIDPatterns: [appText])
            guard !pattern.bundleIDs.isEmpty || !pattern.bundleIDPrefixes.isEmpty else { return .failure(.invalidApp) }
            app = pattern
        }
        var site: SitePattern?
        if let siteText {
            guard let pattern = SitePattern(siteText) else { return .failure(.invalidSite) }
            site = pattern
        }
        return .success(CompiledRule(projectID: rule.projectID, app: app, site: site, title: title))
    }

    func matches(_ event: ActivityEvent) -> Bool {
        if let app {
            guard let bundleID = event.appBundleID, app.excludes(bundleID: bundleID) else { return false }
        }
        if let site {
            guard let url = event.url, site.matches(url) else { return false }
        }
        if let title {
            guard let windowTitle = event.windowTitle,
                  windowTitle.range(of: title, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            else { return false }
        }
        return true
    }
}

/// A domain plus an optional path prefix.
private struct SitePattern: Sendable {
    let domain: Blocklist
    /// Lowercased, without a trailing `/`; empty for the whole site.
    let path: String

    init?(_ entry: String) {
        var text = entry
        // Only a real scheme is removed: in `a.com/x?next=https://b.com` the
        // `://` belongs to the query, which is cut off below.
        if let scheme = text.range(of: "://"), Self.isScheme(text[..<scheme.lowerBound]) {
            text = String(text[scheme.upperBound...])
        }
        if let end = text.firstIndex(where: { "?#".contains($0) }) { text = String(text[..<end]) }
        var path = ""
        if let slash = text.firstIndex(of: "/") {
            path = String(text[slash...])
            text = String(text[..<slash])
        }
        let domain = Blocklist(domains: [text])
        guard !domain.domains.isEmpty else { return nil }
        self.domain = domain
        path = (path.removingPercentEncoding ?? path).lowercased()
        while path.hasSuffix("/") { path.removeLast() }
        self.path = path
    }

    private static let letters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let schemeCharacters = letters.union(CharacterSet(charactersIn: "0123456789+.-"))

    /// RFC 3986: an ASCII letter, then letters, digits, `+`, `.` or `-`.
    private static func isScheme(_ text: Substring) -> Bool {
        guard let first = text.unicodeScalars.first, letters.contains(first) else { return false }
        return text.unicodeScalars.allSatisfy(schemeCharacters.contains)
    }

    func matches(_ url: String) -> Bool {
        guard let components = URLComponents(string: url), let host = components.host, !host.isEmpty,
              Blocklist.canonicalHost(host) != nil, domain.excludes(host: host)
        else { return false }
        guard !path.isEmpty else { return true }
        let pagePath = components.path.lowercased()
        return pagePath == path || pagePath.hasPrefix(path + "/")
    }
}
