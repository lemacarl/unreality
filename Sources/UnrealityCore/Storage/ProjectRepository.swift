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
    /// The name is blank or longer than ``ProjectLimits/nameLength``.
    case invalidName
    /// Another project has this name (compared without case).
    case duplicateName
    /// No project has this id.
    case projectNotFound(ProjectID)
    /// A rule can never match (``ProjectRule/problem``), or a condition is
    /// longer than ``ProjectLimits/conditionLength``. Nothing was stored.
    case invalidRule(index: Int)
    /// More than ``ProjectLimits/rules`` rules.
    case tooManyRules
}

/// Stores projects and their grouping rules (#37): names and rule text as the
/// user typed them (names trimmed). Calls are synchronous and thread-safe;
/// call them off the main actor. Kept by delete-all, like the settings.
public protocol ProjectRepository: Sendable {
    /// Every project, by name (without case).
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
        try writer.read { database in
            try Row.fetchAll(database, sql: "SELECT id, name FROM projects ORDER BY name COLLATE NOCASE, id")
                .map { Project(id: $0["id"], name: $0["name"]) }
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
            try Self.checkUnique(name, except: id, database)
            try database.execute(sql: "UPDATE projects SET name = ? WHERE id = ?", arguments: [name, id])
            if database.changesCount == 0 { throw ProjectStorageError.projectNotFound(id) }
        }
    }

    func deleteProject(_ id: ProjectID) throws {
        try writer.write { database in
            try database.execute(sql: "DELETE FROM project_rules WHERE project_id = ?", arguments: [id])
            try database.execute(sql: "DELETE FROM projects WHERE id = ?", arguments: [id])
            if database.changesCount == 0 { throw ProjectStorageError.projectNotFound(id) }
        }
    }

    func rules() throws -> [ProjectRule] {
        try writer.read { database in
            try Row.fetchAll(
                database, sql: "SELECT project_id, app, site, title_contains FROM project_rules ORDER BY position"
            ).map { row in
                ProjectRule(
                    projectID: row["project_id"], app: row["app"], site: row["site"],
                    titleContains: row["title_contains"]
                )
            }
        }
    }

    func replaceRules(_ rules: [ProjectRule]) throws {
        guard rules.count <= ProjectLimits.rules else { throw ProjectStorageError.tooManyRules }
        for (index, rule) in rules.enumerated() {
            let conditions = [rule.app, rule.site, rule.titleContains].compactMap { $0 }
            if rule.problem != nil || conditions.contains(where: { $0.count > ProjectLimits.conditionLength }) {
                throw ProjectStorageError.invalidRule(index: index)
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
    }

    private static func validName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= ProjectLimits.nameLength else { throw ProjectStorageError.invalidName }
        return trimmed
    }

    private static func checkUnique(_ name: String, except id: ProjectID?, _ database: Database) throws {
        let other = try ProjectID.fetchOne(
            database, sql: "SELECT id FROM projects WHERE name = ? COLLATE NOCASE", arguments: [name]
        )
        if let other, other != id { throw ProjectStorageError.duplicateName }
    }
}
