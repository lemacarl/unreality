import Foundation
import GRDB

/// A project time is grouped into (#37).
public struct Project: Sendable, Equatable, Identifiable {
    public var id: ProjectID
    public var name: String

    public init(id: ProjectID, name: String) {
        self.id = id
        self.name = name
    }
}

/// Why a project or rule was not stored.
public enum ProjectStorageError: Error, Sendable, Equatable {
    /// The name is blank, longer than ``ProjectLimits/nameLength`` or holds
    /// a line break or other control character.
    case invalidName
    /// Another project has this name (compared without case or width,
    /// Unicode-aware: `Über` and `über` are the same).
    case duplicateName
    /// No project has this id.
    case projectNotFound(ProjectID)
    /// The rule at `index` can never match (``ProjectRule/problem``).
    /// Nothing was stored.
    case invalidRule(index: Int, ProjectRuleProblem)
    /// A condition of the rule at `index` is longer than
    /// ``ProjectLimits/conditionLength``. Nothing was stored.
    case conditionTooLong(index: Int)
    /// More than ``ProjectLimits/rules`` rules.
    case tooManyRules
}

/// Stores projects and their grouping rules (#37): names and rule text as the
/// user typed them (names trimmed). Calls are synchronous and thread-safe;
/// call them off the main actor. Kept by delete-all, like the settings, and
/// exported. Project ids are never reused. Deletes and renames zero the old text (`secure_delete`) and
/// then try to truncate the write-ahead log, which may still hold it until
/// a later truncation (retention) if another connection is reading.
public protocol ProjectRepository: Sendable {
    /// Every project, by name (`localizedStandardCompare`, as Finder sorts).
    func projects() throws -> [Project]
    @discardableResult
    func addProject(named name: String) throws -> Project
    func renameProject(_ id: ProjectID, to name: String) throws
    /// Deletes the project and its rules. Its time becomes unassigned.
    func deleteProject(_ id: ProjectID) throws
    /// Every rule, in matching order.
    func rules() throws -> [ProjectRule]
    /// Replaces every rule, in `rules`' order, in one write. Every rule must
    /// be valid and name an existing project; otherwise nothing changes.
    func replaceRules(_ rules: [ProjectRule]) throws
}

/// Limits ``ProjectRepository`` enforces.
public enum ProjectLimits {
    /// Longest project name, in characters, after trimming.
    public static let nameLength = 100
    /// Longest rule condition, in characters.
    public static let conditionLength = 255
    /// Most rules stored.
    public static let rules = 1000
}

extension ProjectRepository {
    /// The stored rules, ready to match.
    public func ruleSet() throws -> ProjectRuleSet {
        ProjectRuleSet(try rules())
    }
}

/// GRDB-backed ``ProjectRepository``. Created by `DatabaseManager`.
struct GRDBProjectRepository: ProjectRepository {
    let writer: any DatabaseWriter

    func projects() throws -> [Project] {
        try writer.read { database in try Self.projects(database) }
    }

    /// The query behind ``projects()``, shared with ``ReadOnlySnapshot``.
    static func projects(_ database: Database) throws -> [Project] {
        try Row.fetchAll(database, sql: "SELECT id, name FROM projects ORDER BY id")
            .map { Project(id: $0["id"], name: $0["name"]) }
            .sorted { lhs, rhs in
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
    }

    func addProject(named name: String) throws -> Project {
        let name = try Self.validName(name)
        return try writer.write { database in
            try Self.checkUnique(name, except: nil, database)
            try database.execute(sql: "INSERT INTO projects (name) VALUES (?)", arguments: [name])
            return Project(id: database.lastInsertedRowID, name: name)
        }
    }

    func renameProject(_ id: ProjectID, to name: String) throws {
        let name = try Self.validName(name)
        try writer.write { database in
            guard try Bool.fetchOne(database, sql: "SELECT 1 FROM projects WHERE id = ?", arguments: [id]) != nil
            else { throw ProjectStorageError.projectNotFound(id) }
            try Self.checkUnique(name, except: id, database)
            try database.execute(sql: "UPDATE projects SET name = ? WHERE id = ?", arguments: [name, id])
        }
        try? writer.truncateWriteAheadLog()
    }

    func deleteProject(_ id: ProjectID) throws {
        try writer.write { database in
            try database.execute(sql: "DELETE FROM project_rules WHERE project_id = ?", arguments: [id])
            try database.execute(sql: "DELETE FROM projects WHERE id = ?", arguments: [id])
            if database.changesCount == 0 { throw ProjectStorageError.projectNotFound(id) }
        }
        try? writer.truncateWriteAheadLog()
    }

    func rules() throws -> [ProjectRule] {
        try writer.read { database in try Self.rules(database) }
    }

    /// The query behind ``rules()``, shared with ``ReadOnlySnapshot``.
    static func rules(_ database: Database) throws -> [ProjectRule] {
        try Row.fetchAll(
            database, sql: "SELECT project_id, app, site, title_contains FROM project_rules ORDER BY position"
        ).map { row in
            ProjectRule(
                projectID: row["project_id"], app: row["app"], site: row["site"],
                titleContains: row["title_contains"]
            )
        }
    }

    func replaceRules(_ rules: [ProjectRule]) throws {
        guard rules.count <= ProjectLimits.rules else { throw ProjectStorageError.tooManyRules }
        for (index, rule) in rules.enumerated() {
            if let problem = rule.problem { throw ProjectStorageError.invalidRule(index: index, problem) }
            let conditions = [rule.app, rule.site, rule.titleContains].compactMap { $0 }
            if conditions.contains(where: { $0.count > ProjectLimits.conditionLength }) {
                throw ProjectStorageError.conditionTooLong(index: index)
            }
        }
        try writer.write { database in
            let known = Set(try ProjectID.fetchAll(database, sql: "SELECT id FROM projects"))
            if let missing = rules.first(where: { !known.contains($0.projectID) }) {
                throw ProjectStorageError.projectNotFound(missing.projectID)
            }
            try database.execute(sql: "DELETE FROM project_rules")
            for (position, rule) in rules.enumerated() {
                try database.execute(
                    sql: """
                    INSERT INTO project_rules (project_id, position, app, site, title_contains)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [rule.projectID, position, rule.app, rule.site, rule.titleContains]
                )
            }
        }
        try? writer.truncateWriteAheadLog()
    }

    private static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= ProjectLimits.nameLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw ProjectStorageError.invalidName }
        return trimmed
    }

    /// Compared in Swift: SQLite's NOCASE folds only ASCII letters.
    private static func checkUnique(_ name: String, except id: ProjectID?, _ database: Database) throws {
        let key = folded(name)
        for row in try Row.fetchAll(database, sql: "SELECT id, name FROM projects") {
            let otherID: ProjectID = row["id"], otherName: String = row["name"]
            if otherID != id, folded(otherName) == key { throw ProjectStorageError.duplicateName }
        }
    }

    private static func folded(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}
