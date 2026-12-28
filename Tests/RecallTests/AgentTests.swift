import Foundation
import RecallComposition
import RecallContracts
import RecallPlatform
@testable import RecallProjects
import Testing

@Test func detectsWithoutLaunchingAndMergesProjectAliases() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let app = root.appending(path: "Antigravity.app/Contents")
    try fm.createDirectory(at: app, withIntermediateDirectories: true)
    try Data().write(to: app.appending(path: "Info.plist"))
    try fm.createDirectory(at: root.appending(path: ".dsh/profiles"), withIntermediateDirectories: true)
    let cli = root.appending(path: "codex")
    try Data("fixture".utf8).write(to: cli)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    try Data().write(to: root.appending(path: "kimi"))
    let storage = try Storage(file: nil, migrations: Projects.tools.migrations)
    let directory = ProjectAgents(storage: storage) {
        AgentProbe(home: root, applications: [root], binaries: [root])
    }
    let a = WorkspaceRecord(id: RecordID("projects"), revision: 1, title: "A", subtitle: "",
                            values: ["tool": " Antigravity "])
    let b = WorkspaceRecord(id: RecordID("projects"), revision: 1, title: "B", subtitle: "",
                            values: ["tool": "AGY"])
    let c = WorkspaceRecord(id: RecordID("projects"), revision: 1, title: "C", subtitle: "",
                            values: ["tool": "旧工具"])
    try await directory.add("Codex CLI")
    let entries = try await directory.entries(projects: [a,b,c])
    #expect(entries.count == 4)
    #expect(entries.first { $0.id == "agy" }?.projectIDs == [a.id, b.id])
    #expect(entries.first { $0.id == "agy" }?.sources == [.application])
    #expect(entries.first { $0.id == "codex" }?.sources == [.executable, .manual])
    #expect(entries.first { $0.id == "dsh" }?.sources == [.configuration])
    #expect(entries.first { $0.id == "旧工具" }?.sources == [])
    try fm.removeItem(at: cli)
    let refreshed = try await directory.entries(projects: [])
    #expect(refreshed.first { $0.id == "codex" }?.sources == [.manual])
    try await directory.removeManualEntry(id: "codex")
    #expect(try await directory.entries(projects: []).count == 2)
}

@Test func manualAgentsAreDurableAndIndependentOfProjectAssignments() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "agents.sqlite")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: url)
    let directory = try #require(workspace.feature(.tools)?.agents)
    for invalid in [" ", "ab\nc", String(repeating: "甲", count: 81)] {
        await #expect(throws: WorkspaceError.self) { try await directory.add(invalid) }
    }
    async let one: Void = directory.add("  My Agent  ")
    async let two: Void = directory.add("my agent")
    _ = try await (one, two)
    let next = try Composition.assemble(Composition.builtins, file: url)
    let reader = try #require(next.feature(.tools)?.agents)
    let entries = try await reader.entries(projects: []).filter { $0.id == "my agent" }
    #expect(entries.count == 1)
    #expect(entries.first?.sources == [.manual])
    var draft = Draft(new: "projects", values: ["name": "示例"])
    draft.values["tool"] = "My Agent"
    let saved = try await next.save(draft)
    try await reader.removeManualEntry(id: "my agent")
    #expect(try await next.list("agents", query: "") == [saved])
    #expect(try await reader.entries(projects: [saved]).first { $0.id == "my agent" }?.sources == [])
}
