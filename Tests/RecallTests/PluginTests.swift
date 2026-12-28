import Foundation
import Testing
import RecallComposition
import RecallContracts
import RecallPlatform
@testable import RecallDesignSystem
@testable import RecallShell

private let pluginRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "plugins")

func hostPluginFile(_ plugin: HostPlugin) -> URL {
    switch plugin {
    case .sites: pluginRoot.appending(path: "sites/Sites.recallplugin")
    case .credentials: pluginRoot.appending(path: "credentials/Credentials.recallplugin")
    }
}

@Test @MainActor func hostPluginsRequireInstallationAndStopOnRemoval() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "plugins.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let host = try #require(workspace.externalPlugins)
    let session = Session()
    await session.load { workspace }
    let model = Workbench(workspace, activatePlugins: session.activatePlugins)
    await model.refreshPlugins()
    #expect(model.pluginLibrary.isEmpty)
    #expect(workspace.plugins.tools.isEmpty)
    #expect(session.credentials == nil)
    model.openSites()
    #expect(model.sitePage == nil)

    for kind in [HostPlugin.credentials, .sites] {
        let package = try await host.inspect(hostPluginFile(kind))
        #expect(package.manifest.hostPlugin == kind)
        let altered = PluginPackage(manifest: package.manifest, archive: package.archive + Data([32]))
        await #expect(throws: WorkspaceError.self) { try await host.install(altered, replacing: nil) }
        let installed = try await host.install(package, replacing: nil)
        await #expect(throws: WorkspaceError.conflict) { try await host.install(package, replacing: nil) }
        await model.refreshPlugins()
        #expect(model.dashboardWidgets.contains(.plugin(installed.id)) == (kind == .sites))
        model.sheet = .preferences(.plugins)
        model.openPlugin(installed)
        #expect(model.activePluginID == kind.rawValue)
        #expect(model.overlay == nil && model.pluginPage == nil)
        if kind == .credentials {
            let vault = try #require(session.credentials?.desk.vault)
            let snapshot = try await vault.create(pin: "2718", backup: nil)
            var item = Credential(kind: .api, projects: [])
            item.name = "本地凭据"
            item.fields[0].value = "fixture"
            _ = try await snapshot.writer.save([item], revision: snapshot.revision)
        }
        if let service = model.sitePage?.service {
            var group = SiteEnvironment()
            group.name = "本地分组"
            _ = try await service.save(group)
        }
        let restarted = LocalPluginHost(database: file)
        var settings = try #require(try await restarted.installed().first)
        #expect(settings.id == installed.id)
        settings.enabled = false
        let disabled = try await restarted.update(settings)
        await #expect(throws: WorkspaceError.conflict) { try await host.remove(installed) }
        await model.refreshPlugins()
        #expect(model.activePluginID == nil)
        #expect(model.pluginLibrary.count == 1 && model.installedPlugins.isEmpty)
        #expect(session.credentials == nil)
        model.openPlugin(installed)
        #expect(model.activePluginID == nil)
        try await host.remove(disabled)
        await model.refreshPlugins()
        #expect(model.pluginLibrary.isEmpty)
        let restored = try await host.install(package, replacing: nil)
        await model.refreshPlugins()
        model.openPlugin(restored)
        if kind == .sites {
            #expect(try await model.sitePage?.service.snapshot().environments.first?.name == "本地分组")
        } else {
            let vault = try #require(session.credentials?.desk.vault)
            #expect(try await vault.unlock(pin: "2718").items.first?.name == "本地凭据")
        }
        try await host.remove(restored)
        await model.refreshPlugins()
        #expect(model.activePluginID == nil && session.credentials == nil)
    }
}

@Test func pluginDraftsInheritProjectsAndRequireExplicitCommit() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "plugins.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "本地整理"]))
    let proposal = Draft(new: "tasks", values: ["title": "检查中文资料"])
    let pending = try workspace.pluginDraft(proposal, context: project)
    #expect(try await workspace.search("中文资料").isEmpty)
    let saved = try await workspace.save(pending)
    #expect(saved.projectID == project.id.key)
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(pending) }
    let restarted = try Composition.assemble(Composition.builtins, file: file)
    let results = try await restarted.assistantSearch("中文资料")
    #expect(results.map(\.id) == [saved.id])
    let edit = Draft(editing: saved)
    #expect(try workspace.pluginDraft(edit, context: nil).values == edit.values)
}

@Test func pluginCatalogAlsoValidatesCustomOfflineTools() async throws {
    let custom = CollaborationTool(name: "example", description: "整理", arguments: [:]) { _ in .text("完成") }
    let workspace = try Workspace([], tools: [custom])
    #expect(workspace.plugins.excluding(["example"])["example"] == nil)
    let available = try #require(workspace.plugins["example"])
    if case .text(let result) = try await available.call([:]) {
        #expect(result == "完成")
    } else { Issue.record("工具未返回文本") }
    #expect(throws: WorkspaceError.self) { try Workspace([], tools: [custom, custom]) }
    let invalid = CollaborationTool(name: "sample", description: "测试", arguments: [:], required: ["q"]) { _ in .text("") }
    #expect(throws: WorkspaceError.self) { try Workspace([], tools: [invalid]) }
}

private let pluginJSON = """
{
  "id":"dev.example.nextsteps","name":"提取下一步","version":"1.0.0",
  "protocol":{"major":1,"minor":2},"runtime":{"kind":"node","entry":"dist/main.mjs"},
  "permissions":["project.document.read","task.propose"],
  "actions":[{"id":"extract","placement":"project.action","title":"从文档提取待办"}]
}
"""

@Test func manifestPreviewOnlyReadsSelectedDeclaration() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(pluginJSON.utf8).write(to: url)
    let manifest = try await PluginManifest.read(url)
    #expect(manifest.actions.first?.title == "从文档提取待办")
    #expect(manifest.permissions == ["project.document.read", "task.propose"])
    #expect(manifest.name == "提取下一步")
    try Data(repeating: 32, count: 1024 * 1024 + 1).write(to: url)
    await #expect(throws: WorkspaceError.invalid(L10n.text("清单超过 1 MiB。"))) { try await PluginManifest.read(url) }
}

@Test func manifestPreviewRejectsUnsupportedDeclarations() {
    let invalid = [
        ("dev.example", "bad id"), ("1.0.0", "v1"), ("\"major\":1", "\"major\":2"),
        ("task.propose", "shell"), ("task.propose", "project.document.read"),
        ("node", "unknown"), ("dist/main.mjs", "../main.mjs"), ("dist/main.mjs", "/tmp/main.mjs"),
        ("project.action", "any.action"), ("\"extract\"", "\"\""),
        ("\"actions\":[", "\"actions\":[{\"id\":\"extract\",\"placement\":\"record.action\",\"title\":\"重复\"},")
    ]
    for (old, new) in invalid {
        let data = Data(pluginJSON.replacingOccurrences(of: old, with: new).utf8)
        #expect(throws: WorkspaceError.self) { try PluginManifest(data: data) }
    }
    #expect(throws: WorkspaceError.self) { try PluginManifest(data: Data()) }
}
