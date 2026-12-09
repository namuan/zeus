import Foundation
import GRDB
import Testing
@testable import OpenZeus

// MARK: - AppConfig tests

@Test func appConfigDecodesFullJSON() throws {
    let json = """
    {
        "terminal": { "pollIntervalSeconds": 5.0, "theme": "dark" },
        "logging": { "maxFileSizeBytes": 1048576 },
        "notifications": { "soundName": "Glass" },
        "storage": { "databaseFileName": "custom.db" },
        "git": { "executablePath": "/usr/local/bin/git", "ghExecutablePath": "/custom/bin/gh" },
        "ui": { "projectListMinWidth": 250 }
    }
    """
    let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
    #expect(config.terminal.pollIntervalSeconds == 5.0)
    #expect(config.terminal.theme == .dark)
    #expect(config.logging.maxFileSizeBytes == 1_048_576)
    #expect(config.notifications.soundName == "Glass")
    #expect(config.storage.databaseFileName == "custom.db")
    #expect(config.git.executablePath == "/usr/local/bin/git")
    #expect(config.git.ghExecutablePath == "/custom/bin/gh")
    #expect(config.ui.projectListMinWidth == 250)
}

@Test func appConfigUsesDefaultsForMissingKeys() throws {
    let json = """
    { "terminal": { "pollIntervalSeconds": 3.0 } }
    """
    let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
    #expect(config.terminal.pollIntervalSeconds == 3.0)
    // Missing keys within terminal section fall back to defaults
    #expect(config.terminal.theme == .system)
    // Entirely missing sections fall back to defaults
    #expect(config.logging.maxFileSizeBytes == 5_242_880)
    #expect(config.notifications.soundName == "Tink")
    #expect(config.storage.appSupportFolderName == "OpenZeus")
    #expect(config.git.executablePath == "/usr/bin/git")
    #expect(config.git.ghExecutablePath == "")
    #expect(config.ui.projectListMinWidth == 200)
}

@Test func appConfigFallsBackToDefaultsOnInvalidJSON() {
    let badData = Data("not valid json {{{".utf8)
    let result = (try? JSONDecoder().decode(AppConfig.self, from: badData))
    #expect(result == nil)  // decoder throws; load() would return .defaults
    // Verify defaults are sensible
    let defaults = AppConfig.defaults
    #expect(defaults.terminal.pollIntervalSeconds == 2.0)
    #expect(defaults.logging.logFileName == "openzeus.log")
}

@Test func appConfigDecodesEmptyObject() throws {
    let config = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
    #expect(config.terminal.pollIntervalSeconds == 2.0)
    #expect(config.terminal.theme == .system)
    #expect(config.logging.logsDirectory == "Library/Logs/OpenZeus")
    #expect(config.notifications.notificationTitle == "Agent finished")
    #expect(config.storage.databaseFileName == "app.db")
    #expect(config.git.executablePath == "/usr/bin/git")
    #expect(config.git.ghExecutablePath == "")
    #expect(config.ui.quickCommandsWidth == 440)
}

@Test func githubPullRequestURLParsesGhJSON() {
    #expect(GitService.pullRequestURL(from: "[]") == nil)
    #expect(GitService.pullRequestURL(from: "not json") == nil)
    #expect(
        GitService.pullRequestURL(from: "[{\"url\":\"https://github.com/example/repo/pull/12\"}]")
            == URL(string: "https://github.com/example/repo/pull/12")
    )
}

@Test func githubCLIResolverPrefersConfiguredExecutable() {
    #expect(GitHubCLIResolver.resolve(configuredPath: "/usr/bin/true", searchPaths: []) == "/usr/bin/true")
    #expect(GitHubCLIResolver.resolve(configuredPath: "/missing/gh", searchPaths: []) == nil)
}

@Test func githubCLIResolverFindsExecutableInSearchPaths() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let executable = directory.appendingPathComponent("gh")
    try Data().write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

    #expect(GitHubCLIResolver.resolve(configuredPath: "", searchPaths: [directory.path]) == executable.path)
}

@Test func githubCLIVerificationRunsAuthStatus() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let executable = directory.appendingPathComponent("gh")
    try Data("#!/bin/sh\nprintf 'Logged in\\n'\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

    let output = try await GitHubCLIResolver.verify(configuredPath: executable.path)

    #expect(output.contains("Logged in"))
}

@Test func githubCLIVerificationReportsFailure() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let executable = directory.appendingPathComponent("gh")
    try Data("#!/bin/sh\nprintf 'authentication required' >&2\nexit 1\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

    do {
        _ = try await GitHubCLIResolver.verify(configuredPath: executable.path)
        Issue.record("Expected GitHub CLI verification to fail")
    } catch {
        #expect(error.localizedDescription.contains("authentication required"))
    }
}

@Test func githubCLIWrapperUsesLoginShellAndIsExecutable() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let wrapper = try GitHubCLIResolver.createLoginShellWrapper(in: directory)
    let contents = try String(contentsOf: wrapper, encoding: .utf8)
    let attributes = try FileManager.default.attributesOfItem(atPath: wrapper.path)
    let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue

    #expect(wrapper.lastPathComponent == "openzeus-gh")
    #expect(contents.contains("/bin/zsh -lc"))
    #expect(contents.contains("exec gh \"$@\""))
    #expect(permissions.map { $0 & 0o111 != 0 } == true)
}

@Test func appConfigFallsBackForUnknownTerminalTheme() throws {
    let json = """
    { "terminal": { "theme": "sepia" } }
    """

    let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))

    #expect(config.terminal.theme == .system)
}

@Test func terminalFontSelectionRoundTrips() throws {
    var config = AppConfig()
    config.terminal.fontFamily = "JetBrainsMono-Bold"
    config.terminal.fontSize = 16
    config.terminal.fontWeight = "bold"

    let data = try JSONEncoder().encode(config)
    let restored = try JSONDecoder().decode(AppConfig.self, from: data)

    #expect(restored.terminal.fontFamily == "JetBrainsMono-Bold")
    #expect(restored.terminal.fontSize == 16)
    #expect(restored.terminal.fontWeight == "bold")
}

@Test func agentStatusCodable() throws {
    let statuses: [AgentStatus] = [.idle, .running, .stopped, .error]
    for status in statuses {
        let data = try #require(try? JSONEncoder().encode(status))
        let decoded = try #require(try? JSONDecoder().decode(AgentStatus.self, from: data))
        #expect(decoded == status)
    }
}

@Test func terminalStateRoundTrip() throws {
    let state = TerminalState(
        lastCommand: "swift build",
        scrollOffset: 42.0,
        customPrompt: "> ",
        environmentOverrides: ["KEY": "VALUE"]
    )
    let data = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(TerminalState.self, from: data)
    #expect(decoded == state)
}

@Test func terminalStateEquality() {
    let a = TerminalState(lastCommand: nil, scrollOffset: nil, customPrompt: nil, environmentOverrides: [:])
    let b = TerminalState(lastCommand: nil, scrollOffset: nil, customPrompt: nil, environmentOverrides: [:])
    #expect(a == b)
}

@Test func taskTerminalLayoutRoundTrip() throws {
    let layout = TaskTerminalLayout(
        primaryWorkingDirectory: "/primary",
        secondaryWorkingDirectory: "/secondary",
        splitOrientation: .vertical,
        focusedPane: .secondary,
        primaryPaneClosed: false
    )
    let state = TerminalState(
        lastCommand: "existing state",
        scrollOffset: 42,
        customPrompt: nil,
        environmentOverrides: ["KEY": "VALUE"],
        taskTerminalLayout: layout
    )

    let decoded = try JSONDecoder().decode(TerminalState.self, from: JSONEncoder().encode(state))

    #expect(decoded == state)
}

@Test func terminalStateDecodesWithoutTaskLayout() throws {
    let data = Data(#"{"environmentOverrides":{}}"#.utf8)

    let decoded = try JSONDecoder().decode(TerminalState.self, from: data)

    #expect(decoded.taskTerminalLayout == nil)
}

@Test @MainActor func appDatabasePersistsTaskTerminalLayout() async throws {
    let db = try AppDatabase(inMemory: ())
    let project = Project(id: UUID(), name: "Terminal Layout", directoryURL: URL(fileURLWithPath: "/tmp"))
    db.insertProject(project)
    var task = AgentTask(
        id: UUID(), projectID: project.id, name: "Task", command: "/bin/zsh",
        environment: [:], workingDirectory: project.directoryURL, status: .idle
    )
    task.terminalState = TerminalState(
        lastCommand: "keep me",
        scrollOffset: 5,
        customPrompt: nil,
        environmentOverrides: ["KEEP": "VALUE"]
    )
    db.insertTask(task)
    let layout = TaskTerminalLayout(
        primaryWorkingDirectory: "/primary",
        secondaryWorkingDirectory: "/secondary",
        splitOrientation: .horizontal,
        focusedPane: .primary,
        primaryPaneClosed: false
    )

    try db.updateTaskTerminalLayout(taskID: task.id, layout: layout)
    try await Task.sleep(for: .milliseconds(50))

    let terminalState = db.task(id: task.id)?.terminalState
    #expect(terminalState?.taskTerminalLayout == layout)
    #expect(terminalState?.lastCommand == "keep me")
    #expect(terminalState?.environmentOverrides == ["KEEP": "VALUE"])
}

@Test @MainActor func savedCommandInsertAndFetch() throws {
    let db = try AppDatabase(inMemory: ())
    let project = Project(id: UUID(), name: "Test", directoryURL: URL(fileURLWithPath: "/tmp"))
    db.insertProject(project)
    let cmd = SavedCommand(id: UUID(), projectID: project.id, command: "swift build")
    db.insertSavedCommand(cmd)
    // Allow ValueObservation to fire
    let fetched = db.savedCommands(for: project.id)
    #expect(fetched.count == 1)
    #expect(fetched.first?.command == "swift build")
    #expect(fetched.first?.projectID == project.id)
}

@Test func worktreeDefaultBranchParsesOriginHead() {
    let output = """
    ref: refs/heads/master\tHEAD
    e5b0a50c2c4d9f30d4fd8da3d5a778b0371c67f2\tHEAD
    """

    #expect(WorktreeService.defaultBranch(from: output) == "master")
}

@Test @MainActor func savedCommandDeleteWorks() throws {
    let db = try AppDatabase(inMemory: ())
    let project = Project(id: UUID(), name: "Test", directoryURL: URL(fileURLWithPath: "/tmp"))
    db.insertProject(project)
    let cmd = SavedCommand(id: UUID(), projectID: project.id, command: "echo hello")
    db.insertSavedCommand(cmd)
    db.deleteSavedCommand(id: cmd.id)
    let fetched = db.savedCommands(for: project.id)
    #expect(fetched.isEmpty)
}

@Test @MainActor func staleMigrationRecordsAreRemovedOnOpen() throws {
    let fileManager = FileManager.default
    let folder = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: folder) }

    let path = folder.appendingPathComponent("app.db").path
    let queue = try DatabaseQueue(path: path)

    // Simulate a DB that went through all v1–v10 migrations (the abandoned-branch path).
    try queue.write { db in
        try db.create(table: "grdb_migrations") { t in
            t.primaryKey("identifier", .text)
        }
        for version in ["v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9", "v10"] {
            try db.execute(sql: "INSERT INTO grdb_migrations(identifier) VALUES (?)", arguments: [version])
        }
        try db.create(table: "projects") { t in
            t.primaryKey("id", .text)
            t.column("name", .text).notNull()
            t.column("directoryURL", .text).notNull()
        }
        try db.create(table: "tasks") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text)
            t.column("name", .text).notNull()
            t.column("taskDescription", .text)
            t.column("command", .text).notNull()
            t.column("environment", .text).notNull().defaults(to: "{}")
            t.column("workingDirectory", .text).notNull()
            t.column("status", .text).notNull().defaults(to: "idle")
            t.column("terminalState", .text)
            t.column("watchMode", .text).notNull().defaults(to: "off")
            t.column("isArchived", .integer).notNull().defaults(to: 0)
            t.column("worktreePath", .text)
            t.column("worktreeBranch", .text)
        }
        try db.create(table: "savedCommands") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text)
            t.column("command", .text).notNull()
        }
        try db.create(table: "projectApps") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text)
            t.column("appPath", .text).notNull()
            t.column("displayName", .text).notNull()
        }
        try db.create(table: "commandUsage") { t in
            t.column("commandId", .text).notNull()
            t.column("projectId", .text).notNull()
            t.column("count", .integer).notNull().defaults(to: 0)
            t.primaryKey(["commandId", "projectId"])
        }
    }

    _ = try AppDatabase(path: path)

    let applied = try queue.read { db in
        try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
    }
    #expect(!applied.contains("v5"))
    #expect(!applied.contains("v9"))
    #expect(!applied.contains("v10"))
    #expect(applied.contains("v1"))
    #expect(applied.contains("v8"))
    #expect(applied.contains("v14"))
}

@Test @MainActor func savedCommandsPersistAcrossDatabaseRestart() throws {
    let fileManager = FileManager.default
    let folder = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: folder) }

    let path = folder.appendingPathComponent("app.db").path

    do {
        let db = try AppDatabase(path: path)
        let project = Project(id: UUID(), name: "Persisted", directoryURL: folder)
        db.insertProject(project)
        db.insertSavedCommand(SavedCommand(id: UUID(), projectID: project.id, command: "swift run OpenZeus"))
    }

    let queue = try DatabaseQueue(path: path)
    let rows = try queue.read { db in
        try Row.fetchAll(db, sql: "SELECT projectId, command FROM savedCommands")
    }
    #expect(rows.count == 1)
    #expect((rows.first?["command"] as String?) == "swift run OpenZeus")

    let reopened = try AppDatabase(path: path)
    let reopenedProject = try #require(reopened.projects.first)
    let fetched = reopened.savedCommands(for: reopenedProject.id)
    #expect(fetched.count == 1)
    #expect(fetched.first?.command == "swift run OpenZeus")
}
