import Foundation
import Testing
import RecallComposition
import RecallContracts

private struct UnexpectedGeneration: TextGeneration {
    func generate(_ text: String) async throws -> String {
        Issue.record("本地工具触发了模型请求")
        throw WorkspaceError.unavailable
    }
}

private struct SampleRecords: RecordReader, RecordWriter {
    func list(query: String) async throws -> [WorkspaceRecord] { [] }
    func save(_ draft: Draft) async throws -> WorkspaceRecord { throw WorkspaceError.unavailable }
}

@Test func pluginCatalogRegistersOnlyExplicitTools() async throws {
    let compare = CollaborationTool(name: "compare", description: "比较候选项",
                                    arguments: ["topic": "主题"], required: ["topic"]) { values in
        .text(values["topic"] ?? "")
    }
    let custom = Feature(id: "sample", title: "需求", symbol: .note,
                         fields: [Field("brief", "描述", required: true), Field("secret", "私有")],
                         reader: SampleRecords(), writer: SampleRecords(), writing: .summary(["brief"]),
                         tools: [compare])
    let workspace = try Workspace([custom])
    #expect(workspace.plugins["draft.tasks"] == nil)
    let tool = try #require(workspace.plugins["compare"])
    if case .text(let value) = try await tool.call(["topic": "海报"]) {
        #expect(value == "海报")
    } else { Issue.record("未返回工具结果") }
    #expect(workspace.plugins["draft.sample"] == nil)
    await #expect(throws: WorkspaceError.self) { try await tool.call(["topic": "a", "secret": "b"]) }
    await #expect(throws: WorkspaceError.self) { try await tool.call(["topic": "  "]) }
    #expect(throws: WorkspaceError.self) { try Workspace([custom], tools: [compare]) }
}

@Test func assistantSearchIsLocalAndOnlyExposesShareableFields() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: UnexpectedGeneration(), providers: [])
    let project = try await workspace.save(Draft(new: "projects", values: [
        "name": "海报", "path": "/private/sample-hidden", "document": "项目范围", "tool": "hidden-tool"
    ]))
    let task = try await workspace.save(workspace.capture("海报", kind: .tasks))
    let note = try await workspace.save(workspace.capture("海报草图交付说明", kind: .notes))
    let link = try await workspace.save(workspace.capture("https://example.org/草图", kind: .bookmarks))
    let source = try #require(workspace.collaborationSource(for: task))
    let related = try await workspace.relatedSources(to: source)
    #expect(Set(related.map(\.id)) == [note.id, project.id])
    let found = try await workspace.assistantSearch("海报 草图")
    #expect(Set(found.map(\.id)) == [note.id, task.id, project.id, link.id])
    #expect(found.count == 4)
    let selected = try #require(workspace.collaborationSource(for: project))
    #expect(selected.text.contains("项目范围"))
    for excluded in ["sample-hidden", "hidden-tool", "交付说明", "example.org", project.id.key.uuidString] {
        #expect(!selected.text.contains(excluded))
    }
}

@Test func pluginDraftsAreCommittedOnceByTheirOwners() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "collaboration.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file, ai: UnexpectedGeneration(), providers: [])
    let inputs: [String: Values] = [
        "projects": ["name": "样本计划"], "notes": ["body": "样本笔记"],
        "tasks": ["title": "核对样本"], "bookmarks": ["url": "https://example.org/样本"]
    ]
    var drafts = [Draft]()
    for (feature, values) in inputs {
        let draft = try workspace.pluginDraft(Draft(new: FeatureID(feature), values: values), context: nil)
        #expect(draft.expectedRevision == nil)
        #expect(draft.id.feature.value == feature)
        drafts.append(draft)
    }
    #expect(try await workspace.search("样本").isEmpty)
    for draft in drafts {
        _ = try await workspace.save(draft)
        await #expect(throws: WorkspaceError.conflict) { try await workspace.save(draft) }
    }
    let restarted = try Composition.assemble(Composition.builtins, file: file)
    #expect(try await restarted.search("样本").count == 4)
}

@Test func cancelledPluginCallsDoNotRun() async {
    let tool = CollaborationTool(name: "test", description: "检查取消", arguments: [:]) { _ in
        Issue.record("已取消的动作仍被执行")
        return .text("")
    }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await tool.call([:])
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}
