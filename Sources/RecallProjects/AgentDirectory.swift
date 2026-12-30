import Foundation
import GRDB
import RecallContracts
import RecallPlatform

struct AgentProbe: Sendable {
    let home: URL
    let applications: [URL]
    let binaries: [URL]

    static func local() -> Self {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        let system = ["/opt/homebrew/bin", "/usr/local/bin"] + path.prefix(32).filter { $0.hasPrefix("/") }.map(String.init)
        let personal = [".local/bin", ".bun/bin", ".volta/bin", ".npm-global/bin", "Library/pnpm", ".opencode/bin"]
        let directories = system.map { URL(fileURLWithPath: $0, isDirectory: true) }
            + personal.map { home.appending(path: $0, directoryHint: .isDirectory) }
        return AgentProbe(home: home, applications: [URL(fileURLWithPath: "/Applications", isDirectory: true),
                                                    home.appending(path: "Applications", directoryHint: .isDirectory)],
                          binaries: Array(Set(directories)))
    }

    struct Rule: Sendable {
        let name: String
        var aliases: [String] = []
        var apps: [String] = []
        var commands: [String] = []
        var files: [String] = []
        var directories: [String] = []
    }

    static let rules = [
        Rule(name: "agy", aliases: ["antigravity", "antigravity cli"], apps: ["Antigravity"],
             files: [".gemini/antigravity-cli/settings.json", ".gemini/antigravity/conversation_summaries.db"],
             directories: [".gemini/antigravity-cli/sessions"]),
        Rule(name: "Codex", aliases: ["codex cli", "openai codex"], apps: ["Codex", "ChatGPT"],
             files: [".codex/config.toml", ".codex/state_5.sqlite"], directories: [".codex/sessions"]),
        Rule(name: "dsh", aliases: ["deepseek harness", "dsh desktop"], apps: ["DSH", "DSH Desktop", "DeepSeek Harness"],
             files: [".dsh/config.yaml"], directories: [".dsh/profiles", ".dsh/sessions", "Library/Application Support/dsh-desktop"]),
        Rule(name: "Claude Code", aliases: ["claude"], commands: ["claude"], files: [".claude/settings.json"],
             directories: [".claude/projects"]),
        Rule(name: "Cursor", aliases: ["cursor-agent"], apps: ["Cursor"], commands: ["cursor", "cursor-agent"],
             files: [".cursor/cli-config.json"], directories: ["Library/Application Support/Cursor/User/workspaceStorage"]),
        Rule(name: "Gemini CLI", aliases: ["gemini"], commands: ["gemini"], files: [".gemini/settings.json"]),
        Rule(name: "OpenCode", apps: ["OpenCode"], files: [".config/opencode/opencode.json", ".config/opencode/opencode.jsonc"]),
        Rule(name: "Windsurf", apps: ["Windsurf"]),
        Rule(name: "Kimi Code", aliases: ["kimi"], commands: ["kimi"], files: [".kimi/config.toml"])
    ]

    static func key(_ name: String) -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rules.first { $0.aliases.contains(value) }?.name.lowercased() ?? value
    }

    func detect(_ rule: Rule) -> [AgentEntry.Source] {
        let manager = FileManager.default
        func exists(_ url: URL, directory: Bool = false) -> Bool {
            var isDirectory: ObjCBool = false
            return manager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue == directory
        }

        var sources = [AgentEntry.Source]()
        if applications.contains(where: { root in
            rule.apps.contains { name in
                let app = root.appending(path: name + ".app")
                if name == "ChatGPT" { return Bundle(url: app)?.bundleIdentifier == ProjectApplication.codex.bundleID }
                return exists(app.appending(path: "Contents/Info.plist"))
            }
        }) { sources.append(.application) }

        let commands = rule.commands.isEmpty ? [rule.name.lowercased()] : rule.commands
        if binaries.contains(where: { root in
            commands.contains { command in
                let url = root.appending(path: command, directoryHint: .notDirectory)
                return exists(url) && manager.isExecutableFile(atPath: url.path)
            }
        }) { sources.append(.executable) }
        if rule.files.contains(where: { exists(home.appending(path: $0)) })
            || rule.directories.contains(where: { exists(home.appending(path: $0), directory: true) }) {
            sources.append(.configuration)
        }
        return sources
    }
}

struct ProjectAgents: AgentDirectory {
    static let migration = Migration("agents.001") { db in
        try db.execute(sql: "CREATE TABLE agents_manual (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL)")
    }

    let storage: Storage
    var probe: @Sendable () -> AgentProbe = { .local() }

    func entries(projects: [WorkspaceRecord]) async throws -> [AgentEntry] {
        let manual = try await storage.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM agents_manual ORDER BY id")
        }
        try Task.checkCancellation()
        let scanner = probe()
        var names = [String: String]()
        var sources = [String: [AgentEntry.Source]]()
        var links = [String: Set<RecordID>]()
        for project in projects {
            let name = project.tool.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let id = AgentProbe.key(name)
            names[id] = name
            links[id, default: []].insert(project.id)
        }
        for name in manual {
            let id = AgentProbe.key(name)
            names[id] = name
            sources[id] = [.manual]
        }
        for rule in AgentProbe.rules {
            try Task.checkCancellation()
            let id = rule.name.lowercased()
            let detected = scanner.detect(rule)
            if !detected.isEmpty || names[id] != nil {
                names[id] = rule.name
                sources[id] = detected + (sources[id] ?? [])
            }
        }
        return names.map { id, name in
            AgentEntry(id: id, name: name, sources: sources[id] ?? [], projectIDs: links[id] ?? [])
        }.sorted { lhs, rhs in
            if lhs.projectIDs.isEmpty != rhs.projectIDs.isEmpty { return !lhs.projectIDs.isEmpty }
            return lhs.id < rhs.id
        }
    }

    func add(_ name: String) async throws {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 80, value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw WorkspaceError.invalid(L10n.text("请输入 1 到 80 个字符的单行名称。"))
        }
        try await storage.write { db in
            try db.execute(sql: "INSERT INTO agents_manual(id, name) VALUES (?, ?) ON CONFLICT(id) DO NOTHING",
                           arguments: [AgentProbe.key(value), value])
        }
    }

    func removeManualEntry(id: String) async throws {
        try await storage.write { db in
            try db.execute(sql: "DELETE FROM agents_manual WHERE id = ?", arguments: [id])
        }
    }
}
