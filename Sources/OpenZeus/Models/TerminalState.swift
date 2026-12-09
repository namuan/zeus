import Foundation

enum TerminalSplitOrientation: String, Codable, Equatable, Sendable {
    case horizontal
    case vertical
}

enum TaskTerminalPane: String, Codable, Equatable, Sendable {
    case primary
    case secondary
}

struct TaskTerminalLayout: Codable, Equatable, Sendable {
    var primaryWorkingDirectory: String
    var secondaryWorkingDirectory: String?
    var splitOrientation: TerminalSplitOrientation?
    var focusedPane: TaskTerminalPane
    var primaryPaneClosed: Bool
}

struct TerminalState: Codable, Equatable, Sendable {
    var lastCommand: String?
    var scrollOffset: Double?
    var customPrompt: String?
    var environmentOverrides: [String: String]
    var taskTerminalLayout: TaskTerminalLayout?

    init(
        lastCommand: String?,
        scrollOffset: Double?,
        customPrompt: String?,
        environmentOverrides: [String: String],
        taskTerminalLayout: TaskTerminalLayout? = nil
    ) {
        self.lastCommand = lastCommand
        self.scrollOffset = scrollOffset
        self.customPrompt = customPrompt
        self.environmentOverrides = environmentOverrides
        self.taskTerminalLayout = taskTerminalLayout
    }
}
