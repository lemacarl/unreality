import Foundation
import Testing
import UnrealityCore

/// Project grouping rules (#37): which project an activity's time goes to.
@Suite("Project grouping rules")
struct ProjectRuleTests {
    static let start = Date(timeIntervalSince1970: 1_700_000_000)

    static func event(
        _ bundleID: String?, title: String? = nil, url: String? = nil, kind: ActivityEventKind? = nil,
        from: Double = 0, to end: Double = 60
    ) -> ActivityEvent {
        ActivityEvent(
            kind: kind ?? (url == nil ? .app : .web), appBundleID: bundleID, windowTitle: title, url: url,
            startedAt: start.addingTimeInterval(from), endedAt: start.addingTimeInterval(end), source: "test"
        )
    }

    private static let xcode = "com.apple.dt.Xcode"
    private static let safari = "com.apple.Safari"

    @Test("no rules: app and web time is unassigned, idle time is in no bucket")
    func unassigned() {
        let rules = ProjectRuleSet.empty
        #expect(rules.bucket(for: Self.event(Self.xcode)) == .unassigned)
        #expect(rules.bucket(for: Self.event(Self.safari, url: "https://example.com/")) == .unassigned)
        #expect(rules.bucket(for: Self.event(nil, kind: .idle)) == nil)
        let idleRule = ProjectRuleSet([ProjectRule(projectID: 1, titleContains: "")])
        #expect(idleRule.bucket(for: Self.event(nil, kind: .idle)) == nil)
    }

    @Test("app patterns: exact and prefix, without case")
    func appPatterns() {
        let rules = ProjectRuleSet([
            ProjectRule(projectID: 1, app: "COM.APPLE.DT.XCODE"),
            ProjectRule(projectID: 2, app: "com.jetbrains.*")
        ])
        #expect(rules.bucket(for: Self.event(Self.xcode)) == .project(1))
        #expect(rules.bucket(for: Self.event("com.jetbrains.intellij")) == .project(2))
        #expect(rules.bucket(for: Self.event("com.jetbrains")) == .project(2))
        #expect(rules.bucket(for: Self.event("com.jetbrainsx.app")) == .unassigned)
        #expect(rules.bucket(for: Self.event("com.apple.dt.Xcode.helper")) == .unassigned)
    }

    @Test("sites: domain and subdomains, path prefix on segment boundaries")
    func sites() {
        let rules = ProjectRuleSet([
            ProjectRule(projectID: 1, site: "https://GitHub.com/lemacarl/unreality/"),
            ProjectRule(projectID: 2, site: "*.atlassian.net")
        ])
        func bucket(_ url: String) -> ProjectBucket? {
            rules.bucket(for: Self.event(Self.safari, url: url))
        }
        #expect(bucket("https://github.com/lemacarl/unreality") == .project(1))
        #expect(bucket("https://www.github.com/LemaCarl/Unreality/pulls/12") == .project(1))
        #expect(bucket("https://github.com/lemacarl/unreality-site") == .unassigned)
        #expect(bucket("https://github.com/lemacarl") == .unassigned)
        #expect(bucket("https://team.atlassian.net/browse/X-1") == .project(2))
        #expect(bucket("https://atlassian.net.example.com/") == .unassigned)
        #expect(bucket("not a url") == .unassigned)
        // A site rule needs a URL.
        #expect(rules.bucket(for: Self.event(Self.safari, title: "github.com")) == .unassigned)
    }

    @Test("site entries: schemes, queries, encoded paths, punycode")
    func siteEntries() {
        func bucket(_ site: String, _ url: String) -> ProjectBucket? {
            ProjectRuleSet([ProjectRule(projectID: 1, site: site)]).bucket(for: Self.event(Self.safari, url: url))
        }
        // A `://` in the query is not a scheme: the rule is for github.com.
        #expect(bucket("github.com/login?next=https://example.com/", "https://example.com/") == .unassigned)
        #expect(bucket("github.com/login?next=https://example.com/", "https://github.com/login") == .project(1))
        #expect(bucket("github.com/x?tab=1#y", "https://github.com/x/y") == .project(1))
        #expect(bucket("https://example.com/", "http://example.com/page") == .project(1))
        #expect(bucket("example.com/a%20b", "https://example.com/a%20b/c") == .project(1))
        #expect(bucket("bücher.de", "https://xn--bcher-kva.de/") == .project(1))
        #expect(bucket("example.com:8080", "https://example.com/") == .project(1))
    }

    @Test("title text: without case or diacritics, as editors show file and project names")
    func titles() {
        let rules = ProjectRuleSet([ProjectRule(projectID: 1, titleContains: "unreality")])
        let vscode = "com.microsoft.VSCode"
        #expect(rules.bucket(for: Self.event(vscode, title: "ProjectRules.swift — Unreality")) == .project(1))
        let accents = ProjectRuleSet([ProjectRule(projectID: 2, titleContains: "resume")])
        #expect(accents.bucket(for: Self.event("com.apple.Pages", title: "Résumé.pages")) == .project(2))
        #expect(rules.bucket(for: Self.event(Self.xcode)) == .unassigned)
    }

    @Test("every condition set must match")
    func allConditions() {
        let rules = ProjectRuleSet([ProjectRule(projectID: 1, app: Self.xcode, titleContains: "Unreality")])
        #expect(rules.bucket(for: Self.event(Self.xcode, title: "Unreality — Main.swift")) == .project(1))
        #expect(rules.bucket(for: Self.event(Self.xcode, title: "Other — Main.swift")) == .unassigned)
        #expect(rules.bucket(for: Self.event("com.microsoft.VSCode", title: "Unreality")) == .unassigned)
    }

    @Test("app and site together match a browser on that site")
    func appAndSite() {
        let rules = ProjectRuleSet([ProjectRule(projectID: 1, app: Self.safari, site: "github.com")])
        #expect(rules.bucket(for: Self.event(Self.safari, url: "https://github.com/x")) == .project(1))
        #expect(rules.bucket(for: Self.event("com.google.Chrome", url: "https://github.com/x")) == .unassigned)
    }

    @Test("what is not stored cannot match: host-only URLs, browsers without titles")
    func notStored() {
        let path = ProjectRuleSet([ProjectRule(projectID: 1, site: "github.com/lemacarl/unreality")])
        #expect(path.bucket(for: Self.event(Self.safari, url: "https://github.com/")) == .unassigned)
        let title = ProjectRuleSet([ProjectRule(projectID: 1, titleContains: "Unreality")])
        #expect(title.bucket(for: Self.event("org.mozilla.firefox")) == .unassigned)
        let local = ProjectRuleSet([ProjectRule(projectID: 1, site: "localhost:3000")])
        #expect(local.bucket(for: Self.event(Self.safari, url: "http://localhost:3000/")) == .unassigned)
    }

    @Test("the first matching rule wins")
    func order() {
        let specific = ProjectRule(projectID: 1, app: Self.xcode, titleContains: "Unreality")
        let broad = ProjectRule(projectID: 2, app: Self.xcode)
        let event = Self.event(Self.xcode, title: "Unreality")
        #expect(ProjectRuleSet([specific, broad]).bucket(for: event) == .project(1))
        #expect(ProjectRuleSet([broad, specific]).bucket(for: event) == .project(2))
    }

    @Test("empty and invalid rules never match", arguments: [
        ProjectRule(projectID: 9),
        ProjectRule(projectID: 9, app: "  ", site: "", titleContains: " "),
        ProjectRule(projectID: 9, app: "*"),
        ProjectRule(projectID: 9, app: "com.*.xcode"),
        ProjectRule(projectID: 9, site: "com"),
        ProjectRule(projectID: 9, site: "*"),
        ProjectRule(projectID: 9, app: "com.apple.*", site: "localhost")
    ])
    func invalid(rule: ProjectRule) {
        let rules = ProjectRuleSet([rule])
        for event in [
            Self.event(Self.xcode, title: "x"),
            Self.event("com.apple.Safari", title: "x", url: "https://example.com/"),
            Self.event("com.apple.Safari", url: "http://localhost/")
        ] {
            #expect(rules.bucket(for: event) == .unassigned)
        }
    }
}
