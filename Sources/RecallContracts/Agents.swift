import Foundation

public struct AgentEntry: Sendable, Identifiable, Equatable {
    public enum Source: String, Sendable {
        case application = "应用"
        case executable = "命令行"
        case configuration = "本地配置"
        case manual = "手动添加"
    }

    public let id: String
    public let name: String
    public let sources: [Source]
    public let projectIDs: Set<RecordID>

    public init(id: String, name: String, sources: [Source], projectIDs: Set<RecordID>) {
        self.id = id
        self.name = name
        self.sources = sources
        self.projectIDs = projectIDs
    }
}

public protocol AgentDirectory: Sendable {
    func entries(projects: [WorkspaceRecord]) async throws -> [AgentEntry]
    func add(_ name: String) async throws
    func removeManualEntry(id: String) async throws
}

public enum ProjectApplication: Hashable, Sendable {
    case codex, antigravity, codexCLI, agy, dsh, code, cursor
    case antigravityHome
    case selected(URL)

    package static let common: [Self] = [.codex, .antigravity, .codexCLI, .agy, .dsh, .code, .cursor]

    package var name: String {
        switch self {
        case .codex: L10n.text("Codex 桌面版")
        case .antigravity, .antigravityHome: L10n.text("Antigravity 桌面版")
        case .codexCLI: "Codex CLI"
        case .agy: "agy CLI"
        case .dsh: "dsh"
        case .code: "Visual Studio Code"
        case .cursor: "Cursor"
        case .selected(let url): url.deletingPathExtension().lastPathComponent
        }
    }

    package var actor: String {
        switch self {
        case .codex, .codexCLI: "Codex"
        case .antigravity, .antigravityHome: "Antigravity"
        case .agy: "agy"
        default: name
        }
    }

    package var bundleID: String? {
        switch self {
        case .codex: "com.openai.codex"
        case .antigravity, .antigravityHome: "com.google.antigravity"
        default: nil
        }
    }

    package var command: String? {
        switch self {
        case .codexCLI: "codex"
        case .agy: "agy"
        case .dsh: "dsh"
        default: nil
        }
    }

    package func sources(in entries: [AgentEntry]) -> [AgentEntry.Source] {
        let id = self == .antigravity ? "agy" : actor.lowercased()
        let sources = entries.first { $0.id == id }?.sources ?? []
        if bundleID != nil { return sources.filter { $0 == .application } }
        if self == .codexCLI || self == .agy { return sources.filter { $0 == .executable } }
        return sources
    }
}

package struct AntigravityFolderChoice: Error {
    package let multiple: Bool
    package init(multiple: Bool) { self.multiple = multiple }
}

public typealias OpenProject = @MainActor @Sendable (String, ProjectApplication) async throws -> Void
