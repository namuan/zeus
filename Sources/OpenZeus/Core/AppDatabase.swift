import Combine
import Foundation
import GRDB

@MainActor
final class AppDatabase: ObservableObject {
    private let dbQueue: DatabaseQueue
    @Published private(set) var projects: [Project] = []
    @Published private(set) var tasks: [AgentTask] = []
    @Published private(set) var savedCommands: [SavedCommand] = []
    private var commandUsageCounts: [UUID: [UUID: Int]] = [:]
    @Published private(set) var projectApps: [ProjectApp] = []

    private var cancellables: [AnyDatabaseCancellable] = []

    convenience init(storage: StorageConfig = StorageConfig()) throws {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folder = appSupport.appendingPathComponent(storage.appSupportFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try self.init(path: folder.appendingPathComponent(storage.databaseFileName).path)
    }

    init(path: String) throws {
        dbQueue = try DatabaseQueue(path: path)
        try Self.migrate(dbQueue)
        startObserving()
    }

    convenience init(inMemory: Void) throws {
        try self.init(path: ":memory:")
    }

    init(databaseQueue: DatabaseQueue) throws {
        dbQueue = databaseQueue
        try Self.migrate(dbQueue)
        startObserving()
    }

    // MARK: - Schema

    private static func migrate(_ db: DatabaseQueue) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "projects") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("directoryURL", .text).notNull()
            }
            try db.create(table: "tasks") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).references("projects", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("taskDescription", .text)
                t.column("command", .text).notNull()
                t.column("environment", .text).notNull().defaults(to: "{}")
                t.column("workingDirectory", .text).notNull()
                t.column("status", .text).notNull().defaults(to: "idle")
                t.column("terminalState", .text)
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "tasks") { t in
                t.add(column: "watchMode", .text).notNull().defaults(to: "off")
            }
        }
        migrator.registerMigration("v3") { db in
            try db.alter(table: "tasks") { t in
                t.add(column: "isArchived", .integer).notNull().defaults(to: 0)
            }
        }
        migrator.registerMigration("v4") { db in
            try db.create(table: "savedCommands") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).references("projects", onDelete: .cascade)
                t.column("command", .text).notNull()
            }
        }
        migrator.registerMigration("v6") { db in
            try db.create(table: "projectApps") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).references("projects", onDelete: .cascade)
                t.column("appPath", .text).notNull()
                t.column("displayName", .text).notNull()
            }
        }
        migrator.registerMigration("v7") { db in
            try db.create(table: "commandUsage") { t in
                t.column("commandId", .text).notNull().references("savedCommands", onDelete: .cascade)
                t.column("projectId", .text).notNull()
                t.column("count", .integer).notNull().defaults(to: 0)
                t.primaryKey(["commandId", "projectId"])
            }
        }
        migrator.registerMigration("v8") { db in
            try db.alter(table: "tasks") { t in
                t.add(column: "worktreePath", .text)
                t.add(column: "worktreeBranch", .text)
            }
        }
        migrator.registerMigration("v11") { db in
            try db.alter(table: "projects") { t in
                t.add(column: "isDeleted", .integer).notNull().defaults(to: 0)
            }
        }
        migrator.registerMigration("v12") { db in
            try db.execute(sql: """
                CREATE TABLE projectApps_new (
                    id TEXT PRIMARY KEY NOT NULL,
                    projectId TEXT REFERENCES projects(id) ON DELETE CASCADE,
                    appPath TEXT NOT NULL,
                    displayName TEXT NOT NULL
                )
            """)
            try db.execute(sql: "INSERT INTO projectApps_new SELECT * FROM projectApps")
            try db.execute(sql: "DROP TABLE projectApps")
            try db.execute(sql: "ALTER TABLE projectApps_new RENAME TO projectApps")
        }
        migrator.registerMigration("v13") { db in
            try db.alter(table: "tasks") { t in
                t.add(column: "notes", .text)
            }
        }
        migrator.registerMigration("v14") { db in
            try db.alter(table: "tasks") { t in
                t.add(column: "worktreeBranchIsOwned", .integer).notNull().defaults(to: 1)
            }
        }
        migrator.registerMigration("v15") { db in
            try db.alter(table: "projects") { t in
                t.add(column: "startupCommandId", .text).references("savedCommands", onDelete: .setNull)
            }
            try db.create(table: "taskStartupCommands") { t in
                t.primaryKey("taskId", .text).references("tasks", onDelete: .cascade)
                t.column("command", .text).notNull()
            }
        }
        try migrator.migrate(db)
        // Remove stale records left by abandoned-branch migrations (v5, v9, v10).
        // These were never part of the canonical schema; deleting them keeps
        // grdb_migrations accurate without adding a new migration.
        try db.write { db in
            try db.execute(
                sql: "DELETE FROM grdb_migrations WHERE identifier IN ('v5', 'v9', 'v10')"
            )
        }
    }

    // MARK: - Observation

    private func startObserving() {
        cancellables.append(
            ValueObservation
                .tracking { db in try Project.filter(Column("isDeleted") == false).order(Column("name")).fetchAll(db) }
                .start(in: dbQueue, scheduling: .immediate, onError: { _ in }, onChange: { [weak self] in
                    self?.projects = $0
                })
        )
        cancellables.append(
            ValueObservation
                .tracking { db in try AgentTask.filter(sql: "projectId IN (SELECT id FROM projects WHERE isDeleted = 0)").fetchAll(db) }
                .start(in: dbQueue, scheduling: .immediate, onError: { _ in }, onChange: { [weak self] in
                    self?.tasks = $0
                })
        )
        cancellables.append(
            ValueObservation
                .tracking { db in try SavedCommand.fetchAll(db) }
                .start(in: dbQueue, scheduling: .immediate, onError: { _ in }, onChange: { [weak self] in
                    self?.savedCommands = $0
                })
        )
        cancellables.append(
            ValueObservation
                .tracking { db -> [UUID: [UUID: Int]] in
                    let rows = try Row.fetchAll(db, sql: "SELECT commandId, projectId, count FROM commandUsage")
                    var dict: [UUID: [UUID: Int]] = [:]
                    for row in rows {
                        guard let cmdID = UUID(uuidString: row["commandId"] as String),
                              let projID = UUID(uuidString: row["projectId"] as String) else { continue }
                        dict[cmdID, default: [:]][projID] = row["count"]
                    }
                    return dict
                }
                .start(in: dbQueue, scheduling: .immediate, onError: { _ in }, onChange: { [weak self] in
                    self?.commandUsageCounts = $0
                })
        )
        cancellables.append(
            ValueObservation
                .tracking { db in try ProjectApp.fetchAll(db) }
                .start(in: dbQueue, scheduling: .immediate, onError: { _ in }, onChange: { [weak self] in
                    self?.projectApps = $0
                })
        )
    }

    // MARK: - Projects

    func insertProject(_ project: Project) {
        try? dbQueue.write { db in try project.insert(db) }
    }

    func setStartupCommand(_ commandID: UUID?, for projectID: UUID) throws {
        try dbQueue.write { db in
            if let commandID {
                guard let command = try SavedCommand.fetchOne(db, key: commandID.uuidString),
                      command.isGlobal || command.projectID == projectID,
                      TaskStartupCommand.isValid(command.command) else {
                    throw TaskStartupCommand.ConfigurationError.invalidCommand
                }
            }
            try db.execute(
                sql: "UPDATE projects SET startupCommandId = ? WHERE id = ?",
                arguments: [commandID?.uuidString, projectID.uuidString]
            )
        }
    }

    func deleteProject(id: UUID) {
        try? dbQueue.write { db in
            try db.execute(sql: "UPDATE projects SET isDeleted = 1 WHERE id = ?", arguments: [id.uuidString])
        }
    }

    // MARK: - Tasks

    func tasks(for projectID: UUID) -> [AgentTask] {
        tasks.filter { $0.projectID == projectID }
    }

    func task(id: UUID) -> AgentTask? {
        tasks.first { $0.id == id }
    }

    func insertTask(_ task: AgentTask) {
        try? dbQueue.write { db in try task.insert(db) }
    }

    func insertNewTask(_ task: AgentTask) throws {
        try dbQueue.write { db in
            try task.insert(db)
            let command = try String.fetchOne(db, sql: """
                SELECT savedCommands.command FROM projects
                JOIN savedCommands ON savedCommands.id = projects.startupCommandId
                WHERE projects.id = ?
                    AND (savedCommands.projectId IS NULL OR savedCommands.projectId = projects.id)
                """, arguments: [task.projectID.uuidString])
            if let command, TaskStartupCommand.isValid(command) {
                try db.execute(
                    sql: "INSERT INTO taskStartupCommands (taskId, command) VALUES (?, ?)",
                    arguments: [task.id.uuidString, command.trimmingCharacters(in: .whitespaces)]
                )
            }
        }
    }

    func takeTaskStartupCommand(taskID: UUID) throws -> String? {
        try dbQueue.write { db in
            let command = try String.fetchOne(db, sql: """
                SELECT command FROM taskStartupCommands
                WHERE taskId = ? AND taskId IN (SELECT id FROM tasks WHERE isArchived = 0)
                """, arguments: [taskID.uuidString])
            guard let command else { return nil }
            try db.execute(sql: "DELETE FROM taskStartupCommands WHERE taskId = ?", arguments: [taskID.uuidString])
            return command
        }
    }

    func updateTask(_ task: AgentTask) {
        try? dbQueue.write { db in try task.update(db) }
    }

    func updateTaskTerminalLayout(taskID: UUID, layout: TaskTerminalLayout) throws {
        try dbQueue.write { db in
            guard var task = try AgentTask.fetchOne(db, key: taskID.uuidString) else { return }
            var terminalState = task.terminalState ?? TerminalState(
                lastCommand: nil,
                scrollOffset: nil,
                customPrompt: nil,
                environmentOverrides: [:]
            )
            terminalState.taskTerminalLayout = layout
            task.terminalState = terminalState
            try task.update(db)
        }
    }

    func deleteTask(id: UUID) {
        try? dbQueue.write { db in
            try db.execute(sql: "DELETE FROM tasks WHERE id = ?", arguments: [id.uuidString])
        }
    }

    // MARK: - Project Apps

    func projectApps(for projectID: UUID) -> [ProjectApp] {
        projectApps.filter { $0.projectID == projectID || $0.isGlobal }
    }

    func insertProjectApp(_ app: ProjectApp) {
        try? dbQueue.write { db in try app.insert(db) }
    }

    func deleteProjectApp(id: UUID) {
        try? dbQueue.write { db in
            try db.execute(sql: "DELETE FROM projectApps WHERE id = ?", arguments: [id.uuidString])
        }
    }

    func promoteProjectAppToGlobal(id: UUID) {
        try? dbQueue.write { db in
            try db.execute(sql: "UPDATE projectApps SET projectId = NULL WHERE id = ?", arguments: [id.uuidString])
        }
    }

    func demoteProjectAppToLocal(id: UUID, projectID: UUID) {
        try? dbQueue.write { db in
            try db.execute(sql: "UPDATE projectApps SET projectId = ? WHERE id = ?", arguments: [projectID.uuidString, id.uuidString])
        }
    }

    // MARK: - Saved Commands

    func savedCommands(for projectID: UUID) -> [SavedCommand] {
        let filtered = savedCommands.filter { $0.projectID == projectID || $0.isGlobal }
        let counts = commandUsageCounts
        return filtered.sorted { a, b in
            (counts[a.id]?[projectID] ?? 0) > (counts[b.id]?[projectID] ?? 0)
        }
    }

    func recordCommandUsage(commandID: UUID, projectID: UUID) {
        try? dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO commandUsage (commandId, projectId, count) VALUES (?, ?, 1)
                    ON CONFLICT (commandId, projectId) DO UPDATE SET count = count + 1
                    """,
                arguments: [commandID.uuidString, projectID.uuidString]
            )
        }
    }

    func promoteToGlobal(id: UUID) {
        guard let cmd = savedCommands.first(where: { $0.id == id }) else { return }
        updateSavedCommand(SavedCommand(id: cmd.id, projectID: nil, command: cmd.command))
    }

    func demoteToProject(id: UUID, projectID: UUID) {
        guard let cmd = savedCommands.first(where: { $0.id == id }) else { return }
        updateSavedCommand(SavedCommand(id: cmd.id, projectID: projectID, command: cmd.command))
    }

    func insertSavedCommand(_ command: SavedCommand) {
        do {
            try dbQueue.write { db in try command.insert(db) }
            if !savedCommands.contains(where: { $0.id == command.id }) {
                savedCommands.append(command)
            }
        } catch {
            print("Failed to insert saved command: \(error)")
        }
    }

    func updateSavedCommand(_ command: SavedCommand) {
        do {
            try dbQueue.write { db in try command.update(db) }
            if let idx = savedCommands.firstIndex(where: { $0.id == command.id }) {
                savedCommands[idx] = command
            }
        } catch {
            print("Failed to update saved command: \(error)")
        }
    }

    func deleteSavedCommand(id: UUID) {
        do {
            try dbQueue.write { db in
                try db.execute(sql: "DELETE FROM savedCommands WHERE id = ?", arguments: [id.uuidString])
            }
            savedCommands.removeAll { $0.id == id }
        } catch {
            print("Failed to delete saved command: \(error)")
        }
    }
}
