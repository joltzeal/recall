import AppKit
import Foundation
import SwiftUI
import Testing
import RecallContracts
import RecallComposition
@testable import RecallDesignSystem

private struct FileModel: ToolCalling {
    func generate(_ text: String) async throws -> String { throw WorkspaceError.unavailable }

    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        func call(_ name: String, _ fields: Values) throws -> ModelCall {
            #expect(functions.contains { $0.name == name })
            let json = try JSONEncoder().encode(fields)
            return ModelCall(id: UUID().uuidString, name: name, arguments: String(decoding: json, as: UTF8.self))
        }
        if history.isEmpty {
            return try ModelTurn(text: "", calls: [
                call("update_plan", ["steps": "running 读取资料\npending 整理归档"]),
                call("inspect_files", ["scope": "selected"]),
                call("run_command", ["name": "uname", "argv": #"["-s","-m"]"#])
            ])
        }
        let listing = history[0].outputs[1]
        #expect(history[0].outputs[2].contains("Darwin"))
        func reference(_ name: String) throws -> String {
            let line = try #require(listing.split(separator: "\n").first { $0.contains(name) })
            return String(try #require(line.split(separator: " ").first))
        }
        let a = try reference("笔记.md")
        let b = try reference("原件.txt")
        let c = try reference("转移.txt")
        if history.count == 1 {
            return try ModelTurn(text: "", calls: [
                call("read_file", ["ref": a, "start": "2", "limit": "1"]),
                call("search_content", ["ref": a, "query": "中文"]),
                call("compare_files", ["ref": a, "other": b]),
                call("run_command", ["name": "grep", "argv": #"["-n","-F","-e","中文"]"#, "ref": a])
            ])
        }
        let results = history[1].outputs
        #expect(results[0] == "2 旧版中文")
        #expect(results[1].contains("旧版中文") && results[2].contains("不同"))
        #expect(results[3] == "2:旧版中文")
        if history.count == 2 {
            return try ModelTurn(text: "", calls: [
                call("update_plan", ["steps": "done 读取资料\nrunning 整理归档"]),
                call("create_directory", ["path": "归档", "reason": "归类"]),
                call("write_file", ["path": "归档/摘要.txt", "content": "新摘要", "reason": "汇总"]),
                call("edit_file", ["ref": a, "old": "旧版中文", "new": "新版中文", "reason": "修订"]),
                call("copy_file", ["ref": b, "path": "副本.txt", "reason": "备份"]),
                call("move_file", ["ref": c, "path": "归档/资料.txt", "reason": "整理"])
            ])
        }
        #expect(history[2].outputs.dropFirst().allSatisfy { $0.contains("等待") })
        return ModelTurn(text: "整理建议已生成。", calls: [])
    }
}

@Test @MainActor func assistantFileReviewsPersistAndApplyOnlyTheSelectedSnapshots() async throws {
    _ = NSApplication.shared
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let folder = root.appending(path: "素材")
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    let db = root.appending(path: "db.sqlite")
    let source = folder.appending(path: "笔记.md")
    let original = "标题\n旧版中文\n"
    try Data(original.utf8).write(to: source)
    try Data("保留".utf8).write(to: folder.appending(path: "原件.txt"))
    try Data("移动".utf8).write(to: folder.appending(path: "转移.txt"))
    let workspace = try Composition.assemble(Composition.builtins, file: db, ai: FileModel(), embedding: nil)
    let service = try #require(workspace.assistant)
    let stream = try await service.connect()
    let draft = AssistantDesk(workspace: workspace, service: service)
    let input = draft.inputFor(BotProfile.primary, quick: true)
    input.selectFolder(folder)
    input.shareText = true
    input.mode = .chat
    #expect(input.folder == nil && !input.shareText)
    input.selectFolder(folder)
    input.mode = .assist
    input.shareNames = true
    input.shareText = true
    input.text = "核对资料并整理归档"
    input.send(to: draft, job: BotProfile.primary, completion: {})
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
        let rows = try await service.history(job: BotProfile.primary, query: "", before: nil)
        if rows.first?.active == false { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    await service.shutdown()
    var shown = false
    for await event in stream {
        if case let .activity(_, live) = event, live.steps.first?.state == .done { shown = true }
    }
    #expect(shown && input.folder == nil && !input.shareNames && !input.shareText)
    #expect(try String(contentsOf: source, encoding: .utf8) == original)
    #expect(!manager.fileExists(atPath: folder.appending(path: "归档").path))
    let reopened = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
    let second = try #require(reopened.assistant)
    let desk = AssistantDesk(workspace: reopened, service: second)
    desk.visible = true
    await desk.reload()
    let run = try #require(desk.history.first)
    let changes = run.toolCards.filter(\.isFileChange)
    try #require(changes.count == 5 && run.status == .question)
    #expect(changes[2].change?.original == original)
    #expect(changes[2].change?.updated == "标题\n新版中文\n")
    let review = AssistantFileReview(run: run, desk: desk, refresh: {})
    let host = NSHostingView(rootView: review.frame(width: 440).recallAppearance())
    host.layoutSubtreeIfNeeded()
    #expect(host.fittingSize.width < 442 && host.fittingSize.height > 250)
    let early = await desk.resolveFiles(run: run, items: [changes[1]], approve: true)
    #expect(early.count == 1)
    let forged = BotAction.file(.write, ["path": "其他.txt", "reason": "替换", "content": "错误"])
    await #expect(throws: WorkspaceError.conflict) {
        try await second.perform(.resolveTool(run: run.id, tool: changes[1].id, accepting: forged))
    }
    let firstBatch = await desk.resolveFiles(run: run, items: Array(changes.prefix(4)), approve: true)
    #expect(firstBatch.isEmpty)
    #expect(try String(contentsOf: source, encoding: .utf8) == "标题\n新版中文\n")
    #expect(try String(contentsOf: folder.appending(path: "归档/摘要.txt"), encoding: .utf8) == "新摘要")
    #expect(try String(contentsOf: folder.appending(path: "副本.txt"), encoding: .utf8) == "保留")
    #expect(manager.fileExists(atPath: folder.appending(path: "转移.txt").path))
    #expect(desk.history.first?.status == .question)
    let last = await desk.resolveFiles(run: run, items: [changes[4]], approve: true)
    #expect(last.isEmpty && desk.history.first?.status == .done)
    #expect(try String(contentsOf: folder.appending(path: "归档/资料.txt"), encoding: .utf8) == "移动")
    #expect(!manager.fileExists(atPath: folder.appending(path: "转移.txt").path))
    await second.shutdown()
}
