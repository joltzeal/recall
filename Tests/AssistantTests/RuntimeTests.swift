import Foundation
import Testing
import RecallContracts
import RecallPlatform
@testable import RecallAssistant

private struct CreationModel: ToolCalling {
    let interrupt: Bool

    func generate(_ text: String) async throws -> String { throw WorkspaceError.unavailable }
    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        #expect(!functions.contains { ["read_file", "edit_file", "compare_files"].contains($0.name) })
        if history.isEmpty {
            return ModelTurn(text: "", calls: [
                ModelCall(id: "clock", name: "current_time", arguments: "{}"),
                ModelCall(id: "mkdir", name: "create_directory", arguments: #"{"path":"导出","reason":"归档"}"#),
                ModelCall(id: "write", name: "write_file", arguments: #"{"path":"导出/报告.md","content":"正文","reason":"生成"}"#)
            ])
        }
        #expect(history[0].outputs.dropFirst().allSatisfy { $0.contains("已按本次授权执行") })
        if interrupt { throw WorkspaceError.unavailable }
        return ModelTurn(text: "已保存报告。", calls: [])
    }
}

@Test(arguments: [true, false]) func assistantScopedCreationRetainsReceiptsOnFailure(_ interrupt: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = CreationModel(interrupt: interrupt)
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: model))
    _ = try await service.connect()
    var run = BotRun(job: BotProfile.primary, text: "新建报告")
    run.localFolder = root
    run.mode = .create
    try await service.perform(.send(run))
    let deadline = ContinuousClock.now + .seconds(6)
    while ContinuousClock.now < deadline {
        if try await service.history(job: run.job, query: "", before: nil).first?.active == false { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let row = try #require(try await service.history(job: run.job, query: "", before: nil).first)
    #expect(row.status == (interrupt ? .failed : .done))
    #expect(row.toolCards.first?.action == .clock)
    #expect(row.toolCards.count == 3 && row.toolCards.allSatisfy { $0.state == .completed })
    #expect(try String(contentsOf: root.appending(path: "导出/报告.md"), encoding: .utf8) == "正文")
    await service.shutdown()
}

@Test func assistantFileGrantRejectsEscapesReplacementsAndConflictingWrites() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let folder = root.appending(path: "授权")
    let outside = root.appending(path: "范围外")
    for url in [folder, outside] { try manager.createDirectory(at: url, withIntermediateDirectories: true) }
    try manager.createSymbolicLink(at: folder.appending(path: "快捷方式"), withDestinationURL: outside)
    let document = folder.appending(path: "文档.md")
    try Data("原文".utf8).write(to: document)
    var run = BotRun(job: BotProfile.primary, text: "改写")
    run.localFolder = folder
    run.folderIdentity = try AssistantFiles.identity(folder)
    run.mode = .investigate
    #expect(!ToolRegistry(run: run).permits(.file(.write)))
    #expect(!ToolRegistry(run: run).permits(.trash))
    #expect(!ToolRegistry(run: run).permits(.file(.read)))
    run.mode = .assist
    for path in ["../跨越.txt", "/tmp/绝对路径.txt", "快捷方式/越界.txt", "文档.md", ".隐藏.txt", "运行.command"] {
        await #expect(throws: WorkspaceError.self) {
            _ = try await AssistantFiles.prepare(.write, fields: ["path": path, "content": "错误"], run: run,
                                                 references: [:], proposals: [])
        }
    }
    let (_, listing) = try await AssistantFiles.inspect(scope: "selected", selected: folder, references: [:],
                                                       order: "largest", recursive: false, offset: 0)
    let file = try #require(listing.first)
    let refs = [file.id: file]
    await #expect(throws: WorkspaceError.self) {
        _ = try await AssistantFiles.prepare(.read, fields: ["ref": file.id], run: run, references: refs, proposals: [])
    }
    run.shareText = true
    await #expect(throws: WorkspaceError.self) {
        _ = try await AssistantFiles.prepare(.edit, fields: ["ref": file.id, "old": "原文", "new": "\0"],
                                             run: run, references: refs, proposals: [])
    }
    let change = try await AssistantFiles.prepare(.edit, fields: ["ref": file.id, "old": "原文", "new": "替换"],
                                                  run: run, references: refs, proposals: [])
    try Data("抢先修改".utf8).write(to: document)
    #expect(throws: WorkspaceError.self) { try AssistantFiles.apply(change, in: run) }
    #expect(try String(contentsOf: document, encoding: .utf8) == "抢先修改")
    try Data([0xff, 0, 1]).write(to: document)
    let (_, binaryRows) = try await AssistantFiles.inspect(scope: "selected", selected: folder, references: [:],
                                                          order: "largest", recursive: false, offset: 0)
    let binary = try #require(binaryRows.first)
    #expect(throws: WorkspaceError.self) {
        _ = try AssistantFiles.commandInput(binary.id, run: run, references: [binary.id: binary])
    }
    let creation = try await AssistantFiles.prepare(.write, fields: ["path": "新建.txt", "content": "正确"],
                                                    run: run, references: refs, proposals: [])
    try manager.moveItem(at: folder, to: root.appending(path: "原位置"))
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    #expect(throws: WorkspaceError.self) { try AssistantFiles.apply(creation, in: run) }
    #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)
    #expect(try manager.contentsOfDirectory(atPath: outside.path).isEmpty)
}

private actor OutputMonitor {
    var values = [String]()
    func record(_ value: String) { values.append(value) }
}

private struct InterruptedPlanModel: ToolCalling {
    let stalls: Bool

    func generate(_ text: String) async throws -> String { throw WorkspaceError.unavailable }

    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        if request.text.contains("继续上次未完成的工作") {
            #expect(request.text.contains("running 核对第 10 组"))
            #expect(request.text.contains("最近回执"))
            return ModelTurn(text: "已接续核对。", calls: [])
        }
        #expect(functions.contains { $0.name == "update_plan" })
        let round = history.count
        if round < 10 {
            let plan = ModelCall(id: "plan-\(round)", name: "update_plan",
                                 arguments: #"{"steps":"running 核对第 \#(round + 1) 组\npending 复核"}"#)
            let check = [1, 4, 7].contains(round)
                ? ModelCall(id: "scan-\(round)", name: "inspect_files", arguments: #"{"scope":"missing"}"#)
                : ModelCall(id: "time-\(round)", name: "current_time", arguments: "{}")
            return ModelTurn(text: "", calls: [plan, check])
        }
        if round == 10 || stalls { return ModelTurn(text: "我接下来会复核。", calls: []) }
        if round == 11 {
            #expect(history.last?.guidance?.contains("未完成步骤") == true)
            return ModelTurn(text: "", calls: [
                ModelCall(id: "more", name: "current_time", arguments: "{}"),
                ModelCall(id: "done", name: "update_plan", arguments: #"{"steps":"done 核对\ndone 复核"}"#)
            ])
        }
        return ModelTurn(text: "已复核，三个位置不可访问。", calls: [])
    }
}

@Test(arguments: [false, true])
func assistantContinuesAfterThreeFailuresAndDoesNotFinishOnAPromise(_ stalls: Bool) async throws {
    let workspace = try Workspace([], ai: InterruptedPlanModel(stalls: stalls))
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: workspace)
    _ = try await service.connect()
    let run = BotRun(job: UUID(), text: "逐组检查")
    try await service.perform(.sendTemporary(run))
    try await service.perform(.sendTemporary(run))
    func waitForResult(_ count: Int) async throws -> [BotRun] {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let rows = try await service.history(job: run.job, query: "", before: nil)
            if rows.count == count && !rows.contains(where: \.active) { return rows }
            try await Task.sleep(for: .milliseconds(20))
        } while .now < deadline
        throw WorkspaceError.unavailable
    }
    let row = try #require(try await waitForResult(1).first)
    #expect(row.toolCards.filter { $0.state == .failed }.count == 3)
    if stalls {
        #expect(row.status == .question && row.pauseReason != nil)
        var legacy = row
        legacy.pauseReason = nil
        legacy.status = .done
        #expect(legacy.interruption != nil)
        try await service.perform(.retry(row.id))
        try await service.perform(.retry(row.id))
        let resumed = try await waitForResult(2)
        #expect(resumed.first?.result == "已接续核对。")
        #expect(resumed.last?.retried == true)
    } else {
        #expect(row.status == .done && row.interruption == nil)
        #expect(row.toolCards.count == 22 && row.latestPlan.allSatisfy { $0.state == .done })
        #expect(row.result.hasPrefix("已复核"))
    }
    await service.shutdown()
}

@Test func assistantCommandsStreamStopTimeoutAndIsolateHandles() async throws {
    let monitor = OutputMonitor()
    let pool = AssistantProcesses()
    let other = AssistantProcesses()
    let arguments = ["-w", "1", "-c", "10"]
    let id = try await pool.start(name: "iostat", arguments: arguments, timeout: 15) { await monitor.record($0) }
    await #expect(throws: WorkspaceError.self) { _ = try await other.output(id, stop: true) }
    let output = try await pool.output(id, stop: false)
    #expect(output.hasPrefix("运行中"))
    #expect(await monitor.values.contains { !$0.isEmpty })
    #expect(try await pool.output(id, stop: true) == "已停止")
    await pool.shutdown()
    await #expect(throws: WorkspaceError.self) { _ = try await pool.output(id, stop: false) }
    await #expect(throws: WorkspaceError.invalid(L10n.text("系统命令超时，已停止。"))) {
        _ = try await AssistantEnvironment.runCommand("iostat", arguments: arguments, timeout: 1) { _ in }
    }
    for (name, args) in [("/bin/sh", ["-c","pwd"]), ("date", ["010100012030"]), ("ps", ["-A","-o","command"])] {
        await #expect(throws: WorkspaceError.self) {
            _ = try await AssistantEnvironment.runCommand(name, arguments: args, timeout: 3) { _ in }
        }
    }
}
