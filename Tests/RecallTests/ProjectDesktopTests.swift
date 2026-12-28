import Foundation
import RecallContracts
import RecallPlatform
import Testing
@testable import RecallComposition
@testable import RecallDesignSystem
@testable import RecallProjects
@testable import RecallShell

private func temporaryFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "测试 ' & " + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@Test func desktopAppDiscoverySeparatesBundleIdentityFromTerminalCommands() throws {
    let fm = FileManager.default
    let root = try temporaryFolder()
    defer { try? fm.removeItem(at: root) }
    func fixture(_ name: String, id: String) throws -> URL {
        let app = root.appending(path: name + ".app")
        let binary = app.appending(path: "Contents/MacOS/Stub")
        try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: binary)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let plist = ["CFBundleIdentifier": id, "CFBundleExecutable": "Stub", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        return app
    }
    let ordinary = try fixture("ChatGPT", id: "com.openai.chat")
    let probe = AgentProbe(home: root, applications: [root], binaries: [])
    let rule = try #require(AgentProbe.rules.first { $0.name == "Codex" })
    #expect(probe.detect(rule).isEmpty)
    #expect(DirectoryAccess.applicationURL(.codex, candidates: [ordinary], roots: [root]) == nil)
    let other = try temporaryFolder()
    defer { try? fm.removeItem(at: other) }
    let codex = other.appending(path: "ChatGPT.app")
    let renamed = try fixture("Custom", id: "com.openai.codex")
    try fm.copyItem(at: renamed, to: codex)
    let antigravity = try fixture("Antigravity", id: "com.google.antigravity")
    let search = [root, other]
    #expect(AgentProbe(home: root, applications: search, binaries: []).detect(rule) == [.application])
    #expect(DirectoryAccess.applicationURL(.codex, candidates: [ordinary], roots: search)?.path == codex.path)
    #expect(DirectoryAccess.applicationURL(.codex, candidates: [renamed], roots: search) == renamed)
    #expect(DirectoryAccess.applicationURL(.antigravity, candidates: [], roots: search)?.path == antigravity.path)
    #expect(DirectoryAccess.applicationURL(.codexCLI, candidates: [codex], roots: search) == nil)
    #expect(DirectoryAccess.applicationURL(.agy, candidates: [antigravity], roots: search) == nil)
    #expect(ProjectApplication.codex.command == nil && ProjectApplication.antigravity.command == nil)
    #expect(ProjectApplication.codexCLI.command == "codex" && ProjectApplication.agy.command == "agy")
    let tools = [AgentEntry(id: "codex", name: "Codex", sources: [.application, .executable], projectIDs: [])]
    #expect(ProjectApplication.codex.sources(in: tools) == [.application])
    #expect(ProjectApplication.codexCLI.sources(in: tools) == [.executable])
}

@Test func antigravityDesktopResolvesOnlyUniqueExactFolderIDs() throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "子项目 + 空格 #")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let id = UUID().uuidString.lowercased()
    func write(_ identifier: String, git: Bool) throws {
        let item: [String: Any] = ["folderUri": folder.absoluteString]
        let resources: [[String: Any]] = [git ? ["gitFolder": item] : item]
        let data = try JSONSerialization.data(withJSONObject: ["id": identifier, "projectResources": ["resources": resources]])
        try data.write(to: root.appending(path: identifier + ".json"))
    }
    try write(id, git: true)
    try Data("invalid".utf8).write(to: root.appending(path: "bad.json"))
    #expect(try AntigravityProject.link(for: folder, index: root).absoluteString == "antigravity://open?project=" + id)
    #expect(throws: AntigravityFolderChoice.self) { try AntigravityProject.link(for: root, index: root) }
    try write(id, git: false)
    #expect(try AntigravityProject.link(for: folder, index: root).query == "project=" + id)
    try write(UUID().uuidString, git: true)
    #expect(throws: AntigravityFolderChoice.self) { try AntigravityProject.link(for: folder, index: root) }
}

@Test(arguments: ProjectHookClient.allCases)
func projectHookInstallationMergesAndRemovesOnlyRecall(_ client: ProjectHookClient) async throws {
    let root = try temporaryFolder()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let id = UUID()
    let binary = root.appending(path: "Recall.app/Contents/MacOS/Recall")
    let files = ProjectHookFiles(binary: binary)
    let folder = root.appending(path: client.directory)
    let url = folder.appending(path: "hooks.json")
    #expect(try await files.state(client, at: root.path, project: id) == .absent)
    #expect(!fm.fileExists(atPath: folder.path))
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let original = client == .codex
        ? #"{"description":"保留","hooks":{"Stop":[{"hooks":[{"type":"command","command":"其他"}]}]}}"#
        : #"{"example":{"enabled":false,"Stop":[{"type":"command","command":"其他"}]}}"#
    try Data(original.utf8).write(to: url)
    try await files.set(client, at: root.path, project: id, enabled: true)
    let first = try Data(contentsOf: url)
    #expect(try await files.state(client, at: root.path, project: id) == .installed)
    try await files.set(client, at: root.path, project: id, enabled: true)
    #expect(try Data(contentsOf: url) == first)
    let config = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
    let key = client == .codex ? "hooks" : "recall-" + id.uuidString
    let events = try #require(config[key] as? [String: [[String: Any]]])
    for event in client.events {
        let entry = try #require(events[event]?.last)
        let grouped = client == .codex || event == "PostToolUse"
        let handler = grouped ? (entry["hooks"] as? [[String: Any]])?.first : entry
        if event == "PostToolUse" { #expect(entry["matcher"] as? String == client.editTools.joined(separator: "|")) }
        #expect(handler?["command"] as? String == binary.quotedExecutable + " --project-hook \(client.rawValue) \(id)")
    }
    let moved = ProjectHookFiles(binary: root.appending(path: "Other/Recall"))
    #expect(try await moved.state(client, at: root.path, project: id) == .outdated)
    try await moved.set(client, at: root.path, project: id, enabled: true)
    #expect(try await moved.state(client, at: root.path, project: id) == .installed)
    try await moved.set(client, at: root.path, project: id, enabled: false)
    let after = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary)
    #expect(after.isEqual(try JSONSerialization.jsonObject(with: Data(original.utf8))))
    let malformed = Data("broken".utf8)
    try malformed.write(to: url)
    await #expect(throws: WorkspaceError.self) { try await files.set(client, at: root.path, project: id, enabled: true) }
    #expect(try Data(contentsOf: url) == malformed)
    let outside = root.appending(path: "elsewhere")
    try fm.moveItem(at: folder, to: outside)
    try fm.createSymbolicLink(at: folder, withDestinationURL: outside)
    await #expect(throws: WorkspaceError.self) { try await files.set(client, at: root.path, project: id, enabled: true) }
}

private func hook(_ fields: [String: Any]) throws -> ProjectHook {
    try JSONDecoder().decode(ProjectHook.self, from: JSONSerialization.data(withJSONObject: fields))
}

@Test func automaticCallbacksSurviveRestartAndPreserveManualProgress() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let binary = root.appending(path: "Recall")
    let files = ProjectHookFiles(binary: binary)
    let database = root.appending(path: "test.sqlite")
    let first = try Composition.assemble(Composition.builtins, file: database)
    let project = try await first.save(Draft(new: "projects", values: [
        "name": "片头", "last": "手工记录", "document": "内部文档", "path": root.path, "projectAccess": "1"
    ]))
    let id = project.id.key
    let task = try await first.save(Draft(new: "tasks", values: ["title": "片头渲染", "projectID": id.uuidString]))
    for client in ProjectHookClient.allCases {
        try await files.set(client, at: root.path, project: id, enabled: true)
        let event = client == .codex ? "hook_event_name" : "hookEventName"
        let start = try hook([event: "SessionStart", "cwd": root.path, "lastUserInput": "原始提问"])
        let result = try await start.receive(in: first, client: client, projectID: id, binary: binary, files: files)
        let text = String(decoding: result.output, as: UTF8.self)
        #expect(text.contains(client == .codex ? "additionalContext" : "injectSteps"))
        #expect(!result.changed && text.contains("--project-update") && text.contains(id.uuidString))
        #expect(!text.contains("原始提问") && !text.contains("内部文档") && !text.contains("片头渲染"))
    }
    let second = try Composition.assemble(Composition.builtins, file: database)
    let stop = try hook(["hook_event_name": "Stop", "cwd": root.path, "session_id": "session", "turn_id": "一",
                         "last_assistant_message": "私密内容"])
    async let a = stop.receive(in: first, client: .codex, projectID: id, binary: binary, files: files)
    async let b = stop.receive(in: second, client: .codex, projectID: id, binary: binary, files: files)
    let changed = try await [a.changed, b.changed]
    #expect(changed.filter { $0 }.count == 1)
    let update = Data("""
        {"id":"\(id)","revision":2,"actor":"Codex","properties":{"帧率":"每秒五十帧"},
         "tasks":[{"id":"\(task.id.key)","revision":1,"stage":"进行中","progress":60}]}
        """.utf8)
    _ = try await Composition.exchange(in: second, at: root.path, report: update)
    let canceled = try hook(["hookEventName": "Stop", "cwd": root.path, "conversationId": "thread",
                             "workspacePaths": [root.path], "fullyIdle": true, "terminationReason": "USER_CANCELED"])
    #expect(try await canceled.receive(in: second, client: .antigravity, projectID: id, binary: binary, files: files).changed)
    let reopened = try Composition.assemble(Composition.builtins, file: database)
    #expect(try await !stop.receive(in: reopened, client: .codex, projectID: id, binary: binary, files: files).changed)
    let saved = try #require(try await reopened.project(at: root.path))
    #expect(saved.values["last"] == "手工记录" && saved.revision == 4)
    #expect(saved.projectReportLabel == "Antigravity · 本轮已取消")
    #expect(try await reopened.search("每秒五十帧") == [saved])
    #expect(try await reopened.list("board", query: "").first { $0.id == task.id }?.taskProgress == 60)
    let reader = try #require(reopened.feature(.projects)?.reader as? any BoardEventReading)
    let events = try await reader.events(for: id, limit: 20).map(\.text)
    #expect(events.contains("Codex · 本轮已结束") && events.contains("Antigravity · 本轮已取消"))
    #expect(!events.joined().contains("私密内容"))
}

@Test func callbackRequiresCurrentOwnershipPermissionAndInstalledHook() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let binary = root.appending(path: "Recall")
    let files = ProjectHookFiles(binary: binary)
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let child = root.appending(path: "子项目")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let project = try await workspace.save(Draft(new: "projects", values: [
        "name": "主项目", "path": root.path, "projectAccess": "1"
    ]))
    _ = try await workspace.save(Draft(new: "projects", values: ["name": "独立", "path": child.path]))
    let id = project.id.key
    func submit(_ path: URL, _ extra: [String: Any] = [:]) async throws -> Bool {
        var input: [String: Any] = ["hookEventName": "Stop", "cwd": path.path, "conversationId": UUID().uuidString,
                                    "fullyIdle": true]
        input.merge(extra) { _, new in new }
        return try await hook(input).receive(in: workspace, client: .antigravity, projectID: id,
                                             binary: binary, files: files).changed
    }
    #expect(try await !submit(root))
    try await files.set(.antigravity, at: root.path, project: id, enabled: true)
    #expect(try await !submit(root, ["fullyIdle": false]))
    #expect(try await !submit(child))
    #expect(try await !submit(root, ["workspacePaths": [root.path, child.path]]))
    #expect(try await !submit(root, ["rootConversationId": "another"]))
    try await files.set(.antigravity, at: root.path, project: id, enabled: false)
    #expect(try await !submit(root))
    try await files.set(.antigravity, at: root.path, project: id, enabled: true)
    var edit = Draft(editing: project)
    edit.values["projectAccess"] = nil
    let denied = try await workspace.save(edit)
    #expect(try await !submit(root))
    #expect(try await workspace.project(at: root.path) == denied)
}

@Test func editHooksAndInterruptionPreserveUpgradedHistory() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let binary = root.appending(path: "Recall")
    let files = ProjectHookFiles(binary: binary)
    let database = root.appending(path: "upgrade.sqlite")
    let old = try Storage(file: database, migrations: Array(Projects.module.migrations.dropLast()))
    let previous = try Workspace([Projects.module.make(Services(storage: old))])
    let project = try await previous.save(Draft(new: "projects", values: [
        "name": "目录升级", "last": "校对字幕", "path": root.path, "projectAccess": "1"
    ]))
    let id = project.id.key
    let workspace = try Composition.assemble(Composition.builtins, file: database)
    #expect(try await workspace.search("校对字幕") == [project])
    let edits = try [
        ProjectHookClient.codex: hook(["hook_event_name": "PostToolUse", "tool_name": "apply_patch",
                                      "cwd": root.path, "session_id": "session", "turn_id": "turn"]),
        .antigravity: hook(["hookEventName": "PostToolUse", "toolCall": ["name": "edit_file"],
                            "cwd": root.path, "conversationId": "test"])
    ]
    for (client, edit) in edits {
        try await files.set(client, at: root.path, project: id, enabled: true)
        #expect(try await edit.receive(in: workspace, client: client, projectID: id, binary: binary, files: files).changed)
        #expect(try await !edit.receive(in: workspace, client: client, projectID: id, binary: binary, files: files).changed)
    }
    let interrupted = try hook(["hook_event_name": "Interrupt", "cwd": root.path,
                                "session_id": "session", "turn_id": "turn"])
    #expect(try await interrupted.receive(in: workspace, client: .codex, projectID: id, binary: binary, files: files).changed)
    let latest = try #require(try await workspace.project(at: root.path))
    #expect(latest.projectReportLabel == "Codex · 本轮已中断")
    #expect(latest.revision == 4)
    let history = try #require(workspace.feature(.projects)?.reader as? any ProgressReading)
    #expect(try await history.history(for: project.id, limit: 4).map(\.last) == ["校对字幕"])
    #expect(try await workspace.list("tasks", query: "").isEmpty)
}
