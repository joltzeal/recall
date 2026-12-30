import Foundation
import Testing
import RecallContracts
import RecallPlatform
@testable import RecallAssistant

private actor ToolModel: ToolCalling {
    var plain = 0
    var requests = [String]()
    let call: ModelCall

    init(_ name: String, _ arguments: String) {
        call = ModelCall(id: "call", name: name, arguments: arguments)
    }

    func generate(_ text: String) async throws -> String {
        plain += 1
        return "文字回答"
    }

    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        requests.append(request.text)
        if let output = history.last?.outputs.first {
            return ModelTurn(text: output, calls: [])
        }
        return ModelTurn(text: "已完成", calls: [call])
    }
}

private func waitForTool(_ service: AssistantService, job: UUID = BotProfile.primary,
                         count: Int = 1) async throws -> [BotRun] {
    let deadline = ContinuousClock.now + .seconds(6)
    repeat {
        let rows = try await service.history(job: job, query: "", before: nil)
        if rows.count == count && !rows.contains(where: \.active) { return rows }
        try await Task.sleep(for: .milliseconds(20))
    } while .now < deadline
    throw WorkspaceError.unavailable
}

@Test func toolReminderUsesLocalSchedulerWithExplicitConsent() async throws {
    let date = Date().addingTimeInterval(3600).ISO8601Format()
    let model = ToolModel("set_reminder", #"{"message":"联系客户","at":"\#(date)"}"#)
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: model))
    _ = try await service.connect()
    let input = BotRun(job: BotProfile.primary, text: "一小时后叫我联系客户")
    try await service.perform(.send(input))
    let row = try #require(try await waitForTool(service).first)
    let tool = try #require(row.toolCards.first)
    #expect(row.status == .question && !row.result.contains("已完成"))
    #expect(try await service.snapshot().next.isEmpty)
    let invalid = BotAction.reminder(message: "过时", date: .distantPast)
    await #expect(throws: WorkspaceError.self) {
        try await service.perform(.resolveTool(run: row.id, tool: tool.id, accepting: invalid))
    }
    #expect(try await service.snapshot().next.isEmpty)
    let when = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up) + 7200)
    let edit = BotAction.reminder(message: "联系设计师", date: when)
    try await service.perform(.resolveTool(run: row.id, tool: tool.id, accepting: edit))
    let snapshot = try await service.snapshot()
    #expect(snapshot.book.jobs.last?.reminder == true)
    #expect(snapshot.book.jobs.last?.telegram == false)
    #expect(snapshot.next[tool.id] == when)
    await service.shutdown()
    #expect(try await service.store.queueDue(when.addingTimeInterval(1)))
    let reminder = try #require(try await service.history(job: tool.id, query: "", before: nil).first)
    #expect(reminder.result == "联系设计师" && reminder.important)
    #expect(await model.requests.count == 2)
}

@Test func toolCallingBlocksUnknownAndMalformedArguments() async throws {
    let cases = [("unknown", "{}"), ("search_workspace", #"{"query":1}"#),
                 ("check_disk_space", #"{"path":"other"}"#), ("set_reminder", "{}")]
    for (name, args) in cases {
        let service = try AssistantService(storage: Storage(file: nil, migrations: []),
                                           workspace: Workspace([], ai: ToolModel(name, args)))
        _ = try await service.connect()
        try await service.perform(.send(BotRun(job: BotProfile.primary, text: "处理一下")))
        let row = try #require(try await waitForTool(service).first)
        #expect(row.status == .failed && row.toolCards.isEmpty)
        await service.shutdown()
    }
}

@Test func toolCallingIsIsolatedFromBackgroundRemoteAndMessageOnlyRequests() async throws {
    let model = ToolModel("check_disk_space", "{}")
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: model))
    var book = BotBook()
    var job = BotJob(name: "定时")
    job.goal = "检查系统盘空间"
    job.schedule = .daily
    job.authorized = true
    book.jobs.append(job)
    try await service.perform(.save(book, token: nil))
    _ = try await service.connect()
    try await service.perform(.runNow(job.id))
    var remote = BotRun(job: BotProfile.primary, text: job.goal)
    remote.remote = true
    try await service.perform(.send(remote))
    var plain = BotRun(job: BotProfile.primary, text: "30分钟后提醒我喝水")
    plain.messageOnly = true
    try await service.perform(.send(plain))
    let primary = try await waitForTool(service, count: 2)
    let automatic = try await waitForTool(service, job: job.id)
    #expect((primary + automatic).allSatisfy { $0.toolCards.isEmpty && $0.result == "文字回答" })
    #expect(await model.requests.isEmpty)
    #expect(await model.plain == 3)
    try await service.perform(.send(BotRun(job: BotProfile.primary, text: "还有多少磁盘空间？")))
    let disk = try #require(try await waitForTool(service, count: 3).first)
    let tool = try #require(disk.toolCards.first)
    #expect(tool.state == .completed)
    await #expect(throws: WorkspaceError.conflict) {
        try await service.perform(.resolveTool(run: disk.id, tool: tool.id, accepting: .disk))
    }
    let saved = try #require(try await waitForTool(service, count: 3).first)
    #expect(saved.result.contains("总容量") && saved.status == .done)
    try await service.perform(.send(BotRun(job: BotProfile.primary, text: "继续")))
    _ = try await waitForTool(service, count: 4)
    #expect(await model.requests.last?.contains(saved.result) == true)
    await service.shutdown()
}

private actor Handbook: ContentProvider {
    nonisolated let name = "Handbook"
    private(set) var opens = 0

    nonisolated func supports(_ url: URL) -> Bool { url.host == "example.org" }

    func read(_ url: URL) async throws -> SourceMaterial { throw WorkspaceError.unavailable }

    func resource(at url: URL) async throws -> ContentResource {
        opens += 1
        return ContentResource(text: "目录", children: [
            .init("第一章") { ContentResource(text: "序言\n\n第一个结论\n其他") },
            .init("第二章") { throw WorkspaceError.unavailable }
        ])
    }
}

private struct ResearchModel: ToolCalling {
    func generate(_ text: String) async throws -> String { "直接回复" }

    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        let reader = try #require(functions.first { $0.name == "read_resource" })
        #expect(!request.text.contains("inspect_files") && !request.text.contains("propose_trash"))
        #expect(!reader.description.contains("https://example.org/manual"))
        #expect(request.messages.last?.content.contains(#"R1 "https://example.org/manual""#) == true)
        func open(_ ref: String, query: String = "") -> ModelTurn {
            let args = #"{"ref":"\#(ref)","query":"\#(query)"}"#
            return ModelTurn(text: "", calls: [ModelCall(id: "\(history.count)", name: reader.name, arguments: args)])
        }
        switch history.count {
        case 0: return open("R1.2")
        case 1:
            #expect(history[0].outputs[0].contains("未执行成功"))
            return open("R1")
        case 2:
            #expect(history[1].outputs[0].contains("R1.2 第一章"))
            return open("R1.2", query: "结论")
        default:
            let output = history[2].outputs[0]
            #expect(output.contains("3 第一个结论") && !output.contains("序言"))
            return ModelTurn(text: "第一章，第 3 行", calls: [])
        }
    }
}

@Test func assistantReadsOnlyIssuedProviderResourcesInAgentMode() async throws {
    let provider = Handbook()
    let workspace = try Workspace([], ai: ResearchModel(), providers: [provider])
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: workspace)
    _ = try await service.connect()
    var input = BotRun(job: BotProfile.primary, text: "请核对 https://example.org/manual 中的结论")
    input.mode = .chat
    try await service.perform(.send(input))
    let first = try #require(try await waitForTool(service).first)
    #expect(first.result == "直接回复")
    #expect(await provider.opens == 0)
    try await service.perform(.send(BotRun(job: input.job, text: input.text)))
    let result = try #require(try await waitForTool(service, count: 2).first)
    #expect(result.result == "第一章，第 3 行")
    #expect(result.toolCards.map(\.state) == [.failed, .completed, .completed])
    #expect(await provider.opens == 1)
    await service.shutdown()
}

@Test func assistantResourcePagesPreserveLongEscapedLines() async throws {
    let source = BotMaterial(title: "附件", text: String(repeating: "\\\"中", count: 4000) + "结尾\n下一行")
    let run = BotRun(job: BotProfile.primary, text: "核对", materials: [source])
    let resources = try ResourceReader(run: run, workspace: Workspace([]))
    let tool = try #require(resources.tools.first)
    guard case .text(let first) = try await tool.call(["ref": "R1"]) else { throw WorkspaceError.unavailable }
    #expect(first == ContextManager.fit(first, bytes: 16384))
    #expect(first.contains("next start=1 offset="))
    let offset = try #require(first.split(separator: "=").last)
    guard case .text(let next) = try await tool.call(["ref": "R1", "start": "1", "offset": String(offset)]) else {
        throw WorkspaceError.unavailable
    }
    let page1 = first.components(separatedBy: "\n")[1].dropFirst(2)
    let page2 = next.components(separatedBy: "\n")[1].dropFirst(2)
    #expect(String(page1) + page2 == source.text.components(separatedBy: "\n")[0])
    #expect(next.contains("2 下一行\nEnd."))
}

private struct LookupModel: ToolCalling {
    func generate(_ text: String) async throws -> String { throw WorkspaceError.unavailable }

    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn {
        let terms = ["工期", "排期", "进度", "计划", "截止"]
        #expect(history.last?.guidance == nil)
        guard history.count < terms.count else {
            return ModelTurn(text: history.last?.outputs.first ?? "", calls: [])
        }
        let tool = try #require(functions.first { $0.name == "lookup_term" })
        let arguments = #"{"term":"\#(terms[history.count])"}"#
        return ModelTurn(text: "", calls: [ModelCall(id: "\(history.count)", name: tool.name, arguments: arguments)])
    }
}

@Test func assistantDistinctLookupsWithIdenticalResultsKeepRunning() async throws {
    let lookup = CollaborationTool(name: "lookup_term", description: "查询", arguments: ["term": "关键词"],
                                   required: ["term"], kind: .lookup) { args in
        .text(args["term"] == "截止" ? "周五" : "无匹配")
    }
    let service = try AssistantService(storage: Storage(file: nil, migrations: []),
                                       workspace: Workspace([], ai: LookupModel()), lookups: [lookup])
    _ = try await service.connect()
    try await service.perform(.send(BotRun(job: BotProfile.primary, text: "什么时候交付？")))
    let row = try #require(try await waitForTool(service).first)
    #expect(row.status == .done && row.result == "周五" && row.toolCards.count == 5)
    await service.shutdown()
}

@Test func assistantAcceptsIndependentReadToolsAndRejectsNameCollisions() async throws {
    let storage = try Storage(file: nil, migrations: [])
    let model = ToolModel("lookup_term", #"{"term":"相位"}"#)
    let workspace = try Workspace([], ai: model)
    let lookup = CollaborationTool(name: "lookup_term", description: "查词", arguments: ["term": "词条"],
                                   required: ["term"], kind: .lookup) { args in
        .text("词条 " + (args["term"] ?? ""))
    }
    let service = try AssistantService(storage: storage, workspace: workspace, lookups: [lookup])
    _ = try await service.connect()
    try await service.perform(.send(BotRun(job: BotProfile.primary, text: "解释一下这个概念")))
    let row = try #require(try await waitForTool(service).first)
    #expect(row.result == "词条 相位")
    #expect(row.toolCards.first?.action == .observation(name: lookup.name, title: lookup.title))
    await service.shutdown()
    for name in ["read_resource", "current_time", "bad name"] {
        let invalid = CollaborationTool(name: name, description: "", arguments: [:], kind: .lookup) { _ in .text("") }
        #expect(throws: WorkspaceError.self) {
            _ = try AssistantService(storage: storage, workspace: workspace, lookups: [invalid])
        }
    }
    let draft = CollaborationTool(name: "write", description: "", arguments: [:]) { _ in .text("") }
    #expect(throws: WorkspaceError.self) {
        _ = try AssistantService(storage: storage, workspace: workspace, lookups: [draft])
    }
}
