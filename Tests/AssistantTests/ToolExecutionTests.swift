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
