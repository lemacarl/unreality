import Foundation
import Testing
@testable import UnrealityCore

@Suite("Project storage (#37)")
struct ProjectRepositoryTests {
    @Test("projects are added, listed by name, renamed and deleted with their rules")
    func projects() throws {
        let repository = try DatabaseManager.inMemory().projectRepository()
        let web = try repository.addProject(named: "  Website ")
        let app = try repository.addProject(named: "app")
        #expect(web.name == "Website")
        #expect(try repository.projects() == [app, web])
        try repository.renameProject(app.id, to: "Unreality")
        #expect(try repository.projects().map(\.name) == ["Unreality", "Website"])
        try repository.replaceRules([
            ProjectRule(projectID: web.id, site: "example.com"),
            ProjectRule(projectID: app.id, app: "com.apple.dt.Xcode")
        ])
        try repository.deleteProject(web.id)
        #expect(try repository.projects().map(\.name) == ["Unreality"])
        #expect(try repository.rules() == [ProjectRule(projectID: app.id, app: "com.apple.dt.Xcode")])
        #expect(throws: ProjectStorageError.projectNotFound(web.id)) { try repository.deleteProject(web.id) }
        #expect(throws: ProjectStorageError.projectNotFound(web.id)) { try repository.renameProject(web.id, to: "X") }
        #expect(throws: ProjectStorageError.projectNotFound(web.id)) {
            try repository.renameProject(web.id, to: "Unreality")
        }
    }

    @Test("names must be non-blank, short enough and unique without case")
    func names() throws {
        let repository = try DatabaseManager.inMemory().projectRepository()
        let first = try repository.addProject(named: "Client")
        #expect(throws: ProjectStorageError.duplicateName) { try repository.addProject(named: "CLIENT") }
        #expect(throws: ProjectStorageError.invalidName) { try repository.addProject(named: "  ") }
        let long = String(repeating: "a", count: ProjectLimits.nameLength + 1)
        #expect(throws: ProjectStorageError.invalidName) { try repository.addProject(named: long) }
        #expect(throws: ProjectStorageError.invalidName) { try repository.addProject(named: "Two\nLines") }
        let umlaut = try repository.addProject(named: "Über")
        #expect(throws: ProjectStorageError.duplicateName) { try repository.addProject(named: "über") }
        try repository.deleteProject(umlaut.id)
        let second = try repository.addProject(named: "Other")
        #expect(throws: ProjectStorageError.duplicateName) { try repository.renameProject(second.id, to: "client") }
        try repository.renameProject(first.id, to: "CLIENT")
        #expect(try repository.projects().map(\.name) == ["CLIENT", "Other"])
    }

    @Test("rules keep their global order and text as typed, and become a rule set")
    func rules() throws {
        let repository = try DatabaseManager.inMemory().projectRepository()
        let one = try repository.addProject(named: "One"), two = try repository.addProject(named: "Two")
        let rules = [
            ProjectRule(projectID: two.id, app: "com.apple.dt.Xcode", titleContains: " Unreality "),
            ProjectRule(projectID: one.id, app: "com.apple.dt.Xcode"),
            ProjectRule(projectID: two.id, site: "https://GitHub.com/lemacarl/unreality")
        ]
        try repository.replaceRules(rules)
        #expect(try repository.rules() == rules)
        try repository.replaceRules(Array(rules.reversed()))
        #expect(try repository.rules() == rules.reversed())
        let event = ProjectRuleTests.event("com.apple.dt.Xcode", title: "Unreality")
        #expect(try repository.ruleSet().bucket(for: event) == .project(one.id))
        try repository.replaceRules([])
        #expect(try repository.rules().isEmpty)
    }

    @Test("invalid rules, unknown projects and too many rules change nothing")
    func refused() throws {
        let repository = try DatabaseManager.inMemory().projectRepository()
        let project = try repository.addProject(named: "P")
        let kept = [ProjectRule(projectID: project.id, app: "com.apple.Notes")]
        try repository.replaceRules(kept)
        let long = String(repeating: "a", count: ProjectLimits.conditionLength + 1)
        let cases: [([ProjectRule], ProjectStorageError)] = [
            ([kept[0], ProjectRule(projectID: project.id)], .invalidRule(index: 1, .noCondition)),
            ([ProjectRule(projectID: project.id, site: "localhost")], .invalidRule(index: 0, .invalidSite)),
            ([ProjectRule(projectID: project.id, titleContains: long)], .conditionTooLong(index: 0)),
            ([ProjectRule(projectID: 999, app: "com.apple.Notes")], .projectNotFound(999)),
            (Array(repeating: kept[0], count: ProjectLimits.rules + 1), .tooManyRules)
        ]
        for (rules, error) in cases {
            #expect(throws: error) { try repository.replaceRules(rules) }
            #expect(try repository.rules() == kept)
        }
    }

    @Test("rule problems name the condition at fault")
    func problems() {
        #expect(ProjectRule(projectID: 1, app: " ", titleContains: "").problem == .noCondition)
        #expect(ProjectRule(projectID: 1, app: "com.*.x").problem == .invalidApp)
        #expect(ProjectRule(projectID: 1, site: "com").problem == .invalidSite)
        #expect(ProjectRule(projectID: 1, app: "com.apple.*", site: "example.com/x").problem == nil)
    }

    @Test("delete-all keeps projects and rules like the settings; the export includes them")
    func keptByDeleteAll() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory)
        let repository = manager.projectRepository()
        let project = try repository.addProject(named: "Kept")
        let rules = [ProjectRule(projectID: project.id, app: "com.apple.Notes")]
        try repository.replaceRules(rules)
        #expect(try !manager.dataTableNames().contains("projects"))
        #expect(try !manager.dataTableNames().contains("project_rules"))
        #expect(try manager.exportedTableNames().contains("projects"))
        #expect(try manager.exportedTableNames().contains("project_rules"))
        #expect(try !manager.exportedTableNames().contains("grdb_migrations"))
        let raw = directory.appending(path: DatabaseManager.rawCaptureFolderName)
        _ = try manager.deleteAllData(folder: RawCaptureFolder(directory: raw), compacts: true)
        #expect(try repository.projects() == [project])
        #expect(try repository.rules() == rules)
        try repository.deleteProject(project.id)
        let next = try repository.addProject(named: "Next")
        #expect(next.id > project.id, "a deleted project's id is not reused, even after delete-all")
    }
}
