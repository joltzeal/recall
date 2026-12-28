import Foundation
import Testing
import RecallContracts
import RecallPlatform
@testable import RecallAssistant

private actor AgentModel: ToolCalling {
    var reference: String?
    var requests = [String]()

    func generate(_ text: String) async throws -> String { throw WorkspaceError.unavailable }

    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        requests.append(request.text + history.flatMap(\.outputs).joined())
        func call(_ name: String, _ args: String) -> ModelTurn {
            ModelTurn(text: "", calls: [ModelCall(id: UUID().uuidString, name: name, arguments: args)])
        }
        if let reference, request.text.hasSuffix("处理刚才那一项") {
            #expect(request.text.contains(reference))
            if history.isEmpty {
                return call("propose_trash", #"{"ref":"\#(reference)","reason":"核对后移除测试对象"}"#)
            }
            #expect(history.last?.outputs.first?.contains("尚未执行") == true)
            return ModelTurn(text: "请确认 \(reference)，其余保留。", calls: [])
        }
        switch history.count {
        case 0:
            #expect(functions.contains { $0.name == "run_system_command" })
            return call("run_system_command", #"{"name":"df","argument":"-k /"}"#)
        case 1:
            #expect(history[0].outputs[0].contains("Filesystem"))
            return call("inspect_files", #"{"scope":"forged"}"#)
        case 2:
            #expect(history[1].outputs[0].contains("未执行成功"))
            return call("inspect_files", #"{"scope":"selected","recursive":"true"}"#)
        case 3:
            let output = history[2].outputs[0]
            let folder = try #require(output.split(separator: "\n").first { $0.contains("目录") && $0.hasPrefix("F") })
            let ref = try #require(folder.split(separator: " ").first)
            return call("inspect_files", #"{"scope":"\#(ref)","order":"oldest"}"#)
        default:
            let output = history[3].outputs[0]
            let log = try #require(output.split(separator: "\n").first { $0.contains("日志") })
            reference = String(try #require(log.split(separator: " ").first))
            return ModelTurn(text: "日志 \(reference ?? "") 可核对，建议保留文档。", calls: [])
        }
    }
}

private func sendAgent(_ service: AssistantService, text: String, folder: URL? = nil) async throws -> BotRun {
    var request = BotRun(job: BotProfile.primary, text: text)
    request.localFolder = folder
    try await service.perform(.send(request))
    let deadline = ContinuousClock.now + .seconds(12)
    repeat {
        let rows = try await service.history(job: request.job, query: "", before: nil)
        if let row = rows.first(where: { $0.id == request.id && !$0.active }) { return row }
        try await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    throw WorkspaceError.unavailable
}

@Test func agentObservesCommandsRecoversDrillsDownAndConfirmsAfterRestart() async throws {
    let manager = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp").appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let selected = root.appending(path: "测试选区")
    let folder = selected.appending(path: "私密目录")
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = folder.appending(path: "私密文件.log")
    try Data("保密正文".utf8).write(to: target)
    let keep = folder.appending(path: "报告.pdf")
    try Data("保存".utf8).write(to: keep)
    let database = root.appending(path: "agent.sqlite")
    let destination = root.appending(path: "模拟废纸篓")
    let files = AssistantFiles { try FileManager.default.moveItem(at: $0, to: destination) }
    let model = AgentModel()
    let workspace = try Workspace([], ai: model)
    let service = try AssistantService(storage: Storage(file: database, migrations: []), workspace: workspace, files: files)
    _ = try await service.connect()
    let run = try await sendAgent(service, text: "清理系统盘垃圾", folder: selected)
    #expect(run.status == .done && run.result.contains("日志"))
    #expect(run.toolCards.first?.action == .command(name: "df", argument: "-k /"))
    #expect(run.toolCards.contains { $0.state == .failed })
    #expect(run.toolCards.last?.files?.contains { $0.url.path == target.path } == true)
    let proposal = try await sendAgent(service, text: "处理刚才那一项")
    try #require(proposal.status == .question && proposal.result.contains("其余保留"))
    let tool = try #require(proposal.toolCards.first)
    #expect(tool.state == .pending && manager.fileExists(atPath: target.path))
    let messages = await model.requests.joined()
    for value in [selected.path, "测试选区", "私密目录", "私密文件", "保密正文", "报告.pdf"] {
        #expect(!messages.contains(value))
    }
    await service.shutdown()
    let reopened = try AssistantService(storage: Storage(file: database, migrations: []), workspace: workspace, files: files)
    await #expect(throws: WorkspaceError.conflict) {
        try await reopened.perform(.resolveTool(run: proposal.id, tool: tool.id,
                                                accepting: .trash(ref: "other", reason: "替换")))
    }
    #expect(manager.fileExists(atPath: target.path))
    let confirm = BotCommand.resolveTool(run: proposal.id, tool: tool.id, accepting: tool.action)
    let unavailable = try AssistantService(storage: Storage(file: database, migrations: []), workspace: workspace,
                                           files: AssistantFiles { _ in throw WorkspaceError.unavailable })
    await #expect(throws: WorkspaceError.self) { try await unavailable.perform(confirm) }
    let pending = try await reopened.history(job: proposal.job, query: "", before: nil)
    #expect(pending.first?.toolCards.first?.state == .pending && manager.fileExists(atPath: target.path))
    await unavailable.shutdown()
    let successes = await withTaskGroup(of: Bool.self) { group in
        for engine in [service, reopened] {
            group.addTask {
                do { try await engine.perform(confirm); return true }
                catch { return false }
            }
        }
        var count = 0
        for await success in group where success { count += 1 }
        return count
    }
    #expect(successes == 1)
    #expect(!manager.fileExists(atPath: target.path) && manager.fileExists(atPath: keep.path))
    #expect(try Data(contentsOf: destination) == Data("保密正文".utf8))
    let rows = try await reopened.history(job: proposal.job, query: "其余保留", before: nil)
    #expect(rows.first?.status == .done && rows.first?.toolCards.first?.state == .completed)
    await reopened.shutdown()
}

@Test func agentRefusesChangedTreesSymlinksAndUntrustedCommands() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let folder = root.appending(path: "子目录")
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "一.log")
    try Data("旧".utf8).write(to: file)
    try manager.createSymbolicLink(at: root.appending(path: "链接"), withDestinationURL: folder)
    let (summary, items) = try await AssistantFiles.inspect(scope: "selected", selected: root, references: [:],
                                                          order: "largest", recursive: true, offset: 0)
    #expect(items.count == 1 && summary.contains("部分统计"))
    let directory = try #require(items.first)
    #expect(directory.stamp != nil)
    let (_, logs) = try await AssistantFiles.inspect(scope: directory.id, selected: root, references: [directory.id: directory],
                                                    order: "oldest", recursive: false, offset: 0, match: ".LOG")
    #expect(logs.count == 1 && logs.first?.kind == "日志")
    let files = AssistantFiles { _ in Issue.record("未经有效确认发生移动") }
    try Data("新".utf8).write(to: file)
    #expect(throws: WorkspaceError.self) { try files.trash(directory) }
    try manager.createSymbolicLink(at: folder.appending(path: "循环"), withDestinationURL: root)
    let (_, changed) = try await AssistantFiles.inspect(scope: "selected", selected: root, references: [:],
                                                       order: "largest", recursive: true, offset: 0)
    #expect(changed.first?.stamp == nil && changed.first?.complete == false)
    await #expect(throws: WorkspaceError.self) {
        _ = try await AssistantEnvironment.command("df", argument: "-k /; echo forbidden")
    }
    await #expect(throws: WorkspaceError.self) {
        _ = try await AssistantEnvironment.command("sh", argument: "-c")
    }
}
