import Foundation
import RecallComposition
import RecallContracts
import Testing

private actor SampleWriter: TextGeneration {
    private(set) var lastRequest = ""
    let reply: String
    init(_ reply: String) { self.reply = reply }

    func generate(_ text: String) async throws -> String {
        lastRequest = text
        return reply
    }
}

@Test func summariesPreserveSourceAndAreSearchable() async throws {
    let ai = SampleWriter("  一段摘要 \n")
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: ai, providers: [])
    for (kind, text) in [(FeatureLayout.tasks, "检查数据"), (.notes, "笔记第一行\n第二行"),
                         (.bookmarks, "https://example.org/path")] {
        var draft = try workspace.capture(text, kind: kind)
        let action = try #require(workspace.feature(kind)?.writing)
        let source = draft.values
        let answer = try await action.generate(using: ai, values: source, includeReference: false)
        #expect(answer == "一段摘要")
        #expect(await ai.lastRequest.contains(text))
        draft.values[action.output] = answer
        let saved = try await workspace.save(draft)
        for (key, value) in source { #expect(saved.values[key] == value) }
        #expect(saved.values["summary"] == "一段摘要")
    }
    #expect(try await workspace.list("board", query: "一段摘要").count == 3)
}

@Test func projectDocumentStaysLocalUntilRequestedAndSurvivesRestart() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let readme = root.appendingPathComponent("README.md")
    try "绿色测试材料".write(to: readme, atomically: true, encoding: .utf8)
    let file = root.appendingPathComponent("workspace.sqlite")
    let ai = SampleWriter("项目文档\n可检索的决策")
    let workspace = try Composition.assemble(Composition.builtins, file: file, ai: ai)
    let feature = try #require(workspace.feature(.projects))
    let action = try #require(feature.writing)
    var draft = feature.draft(text: "材料库")
    draft.values["path"] = root.path
    let project = try await workspace.save(draft)
    #expect(await ai.lastRequest.isEmpty)
    _ = try await action.generate(using: ai, values: project.values, includeReference: false)
    #expect(await !ai.lastRequest.contains("绿色测试材料"))
    var edit = Draft(editing: project)
    edit.values[action.output] = try await action.generate(using: ai, values: project.values, includeReference: true)
    let request = await ai.lastRequest
    #expect(request.contains("绿色测试材料"))
    #expect(!request.contains(root.lastPathComponent))
    let saved = try await workspace.save(edit)
    let reopened = try Composition.assemble(Composition.builtins, file: file)
    #expect(try await reopened.list("projects", query: "可检索的决策") == [saved])
    #expect(try String(contentsOf: readme, encoding: .utf8) == "绿色测试材料")
    let stale = edit
    await #expect(throws: WorkspaceError.conflict) { try await reopened.save(stale) }
}

@Test func unsafeOrMissingEvidenceNeverReachesProvider() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let unselected = root.appendingPathComponent("unselected.txt")
    try "unselected".write(to: unselected, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("README.md"),
                                              withDestinationURL: unselected)
    let ai = SampleWriter("")
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: ai)
    let action = try #require(workspace.feature(.projects)?.writing)
    await #expect(throws: WorkspaceError.self) {
        try await action.generate(using: ai, values: ["path": root.path], includeReference: true)
    }
    let summary = WritingAction.summary(["body"])
    for content in ["   ", String(repeating: "x", count: 131072)] {
        await #expect(throws: WorkspaceError.self) {
            try await summary.generate(using: ai, values: ["body": content], includeReference: false)
        }
    }
    #expect(await ai.lastRequest.isEmpty)
    await #expect(throws: WorkspaceError.self) {
        try await summary.generate(using: ai, values: ["body": "正文"], includeReference: false)
    }
}

@Test func projectUpdateUsesOnlySelectedSnapshotsAndWaitsForConfirmation() async throws {
    let ai = SampleWriter("新文档\n请核对归档")
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: ai, providers: [])
    let project = try await workspace.save(Draft(new: "projects", values: [
        "name": "资料库", "path": "/仅本地路径", "tool": "本地工具", "last": "过去进度",
        "next": "下个目标", "document": "旧文档"
    ]))
    let feature = try #require(workspace.feature(.projects))
    let action = try #require(feature.writing)
    let note = try await workspace.save(Draft(new: "notes", values: [
        "title": "联调", "body": "笔记第一行\n第二行", "projectID": project.id.key.uuidString,
        "summary": "独立摘要", "tags": "私有标签"
    ]))
    let unselected = try await workspace.save(Draft(new: "notes", values: [
        "body": "未选择的笔记", "projectID": project.id.key.uuidString
    ]))
    _ = try await workspace.save(workspace.capture("无关笔记", kind: .notes))
    let link = try await workspace.save(workspace.capture("https://example.org/", kind: .bookmarks))
    let task = try await workspace.save(workspace.capture("核对关联", kind: .tasks))
    let done = try await workspace.save(task.changingStage(to: .completed))
    let archive = try #require(workspace.noteArchive)
    for row in [link, note, done] { try await archive.setLink(row.id, project.id, enabled: true) }
    let candidates = try await workspace.projectMaterials(for: project.id)
    #expect(candidates.count == 3)
    #expect(Set(candidates.map(\.id)) == [.record(note.id), .record(done.id), .record(unselected.id)])
    let draft = Draft(editing: project)
    let selected = candidates.filter { $0.id != .record(unselected.id) }
    let input = draft.documentInput(includeDocument: false, materials: selected)
    let request = try await action.prepare(values: input, includeReference: false)
    #expect(await ai.lastRequest.isEmpty)
    for included in ["资料库", "联调", "笔记第一行\n第二行", Stage.completed.localizedLabel, "核对关联"] {
        #expect(request.text.contains(included))
    }
    for excluded in ["仅本地路径", "本地工具", "过去进度", "下个目标", "旧文档", "独立摘要", "私有标签",
                     "未选择的笔记", "无关笔记", "example.org", project.id.key.uuidString] {
        #expect(!request.text.contains(excluded))
    }
    let answer = try await request.generate(using: ai)
    #expect(await ai.lastRequest == request.text)
    #expect(try await workspace.list(feature.id, query: "") == [project])
    let reader = try #require(feature.reader as? any ProjectDocumentReading)
    let history = try await reader.history(for: project.id, limit: 10)
    let full = draft.documentInput(includeDocument: true, materials: history.map(ProjectMaterial.init(progress:)))
    let withHistory = try await action.prepare(values: full, includeReference: false)
    #expect(withHistory.text.contains("过去进度"))
    #expect(withHistory.text.contains("下个目标"))
    #expect(withHistory.text.contains("旧文档"))
    let handoff = AppLanguage.current == .english
        ? "# 资料库\n\n## Last progress\n过去进度\n\n## Next step\n下个目标\n\n## Project document\n旧文档"
        : "# 资料库\n\n## 上次进度\n过去进度\n\n## 下一步\n下个目标\n\n## 项目文档\n旧文档"
    #expect(project.projectHandoff == handoff)
    var confirmed = draft
    confirmed.values[action.output] = answer
    let saved = try await workspace.save(confirmed)
    #expect(try await workspace.search("核对归档") == [saved])
    #expect(try await reader.documents(for: project.id, before: saved.revision, limit: 1).first?.text == "旧文档")
    #expect(saved.values["materials"] == nil)
}

@Test func previewFreezesReadmeAndRejectsOversizedInput() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "README.md")
    try "预览内容".write(to: file, atomically: true, encoding: .utf8)
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let action = try #require(workspace.feature(.projects)?.writing)
    let request = try await action.prepare(values: ["name": "项目", "path": root.path], includeReference: true)
    try "后续修改".write(to: file, atomically: true, encoding: .utf8)
    let ai = SampleWriter("草稿")
    _ = try await request.generate(using: ai)
    #expect(await ai.lastRequest == request.text)
    #expect(request.text.contains("预览内容"))
    #expect(!request.text.contains("后续修改"))
    #expect(!request.text.contains(root.lastPathComponent))
    await #expect(throws: WorkspaceError.self) {
        try await action.prepare(values: ["materials": String(repeating: "测", count: 44000)], includeReference: false)
    }
}

private actor DelayedWriter: TextGeneration {
    var continuation: CheckedContinuation<String, Never>?
    func generate(_ text: String) async throws -> String {
        await withCheckedContinuation { continuation = $0 }
    }
    func finish() { continuation?.resume(returning: "迟到的文档") }
}

@Test func cancelledFailedAndStaleProjectUpdatesPreserveNewerValues() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "更新", "document": "原稿"]))
    let action = try #require(workspace.feature(.projects)?.writing)
    let request = try await action.prepare(values: project.values, includeReference: false)
    let ai = DelayedWriter()
    let operation = Task { try await request.generate(using: ai) }
    while await ai.continuation == nil { await Task.yield() }
    operation.cancel()
    await ai.finish()
    await #expect(throws: CancellationError.self) { try await operation.value }
    await #expect(throws: WorkspaceError.self) { try await request.generate(using: SampleWriter(" ")) }
    #expect(try await workspace.list("projects", query: "") == [project])
    var edit = Draft(editing: project)
    edit.values["next"] = "另一个窗口的新值"
    let next = try await workspace.save(edit)
    var draft = Draft(editing: project)
    draft.values[action.output] = try await request.generate(using: SampleWriter("保留草稿"))
    let stale = draft
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(stale) }
    #expect(stale.values["document"] == "保留草稿")
    #expect(try await workspace.list("projects", query: "") == [next])
    let archive = try #require(workspace.feature(.projects)?.reader as? any ProjectDocumentReading)
    #expect(try await archive.documents(for: project.id, before: 9, limit: 10).isEmpty)
}
