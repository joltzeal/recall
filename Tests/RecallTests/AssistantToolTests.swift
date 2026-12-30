import AppKit
import SwiftUI
import Testing
import RecallContracts
import RecallComposition
@testable import RecallPlatform
@testable import RecallDesignSystem

private final class ToolGateway: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private var body: Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let size = stream.read(&buffer, maxLength: buffer.count)
            if size <= 0 { break }
            data.append(contentsOf: buffer.prefix(size))
        }
        return data
    }

    override func startLoading() {
        guard let url = request.url, url.path == "/v1/chat/completions",
              let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let transcript = payload["messages"] as? [[String: Any]],
              transcript.first?["role"] as? String == "system",
              let instructions = transcript.first?["content"] as? String,
              !instructions.contains("inspect_files"), !instructions.contains("propose_trash"),
              transcript.dropFirst().first?["role"] as? String == "user" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let messages = Array(transcript.dropFirst())
        let definitions = payload["tools"] as? [[String: Any]]
        let names = definitions?.compactMap { ($0["function"] as? [String: Any])?["name"] as? String } ?? []
        var code = 200
        let reply: String
        if payload["model"] as? String == "conversation" {
            let roles = messages.compactMap { $0["role"] as? String }
            let contents = messages.compactMap { $0["content"] as? String }
            let first = roles == ["user"] && contents == ["第一问"]
            let second = roles == ["user", "assistant", "user"] && contents == ["第一问", "[重要]第一答", "追问"]
            if definitions != nil || instructions.contains("[需要你]") || !(first || second) { code = 400 }
            reply = #"data: {"choices":[{"delta":{"content":"[重要]第一答"},"finish_reason":"stop"}]}"#
        } else if payload["model"] as? String == "continue" && messages.count == 1 {
            reply = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"p","function":{"name":"update_plan","arguments":"{\"steps\":\"running 核对\"}"}}]},"finish_reason":"tool_calls"}]}"#
        } else if payload["model"] as? String == "continue" && messages.count == 3 {
            reply = #"data: {"choices":[{"delta":{"content":"我来核对。"},"finish_reason":"stop"}]}"#
        } else if payload["model"] as? String == "continue" && messages.count == 5,
                  messages[3]["role"] as? String == "assistant", messages[3]["tool_calls"] == nil,
                  messages[4]["role"] as? String == "user", names.contains("update_plan") {
            reply = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"q","function":{"name":"update_plan","arguments":"{\"steps\":\"done 核对\"}"}}]},"finish_reason":"tool_calls"}]}"#
        } else if payload["model"] as? String == "continue" && messages.count == 7 {
            reply = #"data: {"choices":[{"delta":{"content":"核对完毕。"},"finish_reason":"stop"}]}"#
        } else if payload["model"] as? String == "fallback" {
            if definitions != nil { code = 422 }
            reply = #"data: {"choices":[{"delta":{"content":"普通回答"},"finish_reason":"stop"}]}"#
        } else if payload["model"] as? String == "truncated" {
            reply = #"""
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"incomplete","function":{"name":"current_time","arguments":"{}"}}]}}]}
            data: [DONE]
            """#
        } else if payload["model"] as? String == "search" && messages.last?["role"] as? String == "user" {
            reply = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"find-id","function":{"name":"search_workspace","arguments":"{\"query\":\"会议纪要\"}"}}]},"finish_reason":"tool_calls"}]}"#
        } else if payload["model"] as? String == "search" && messages.last?["tool_call_id"] as? String == "find-id",
                  let result = messages.last?["content"] as? String, result.contains((AppLanguage.current == .english ? "Found" : "找到")), !result.contains("复盘") {
            reply = #"data: {"choices":[{"delta":{"content":"找到匹配资料"},"finish_reason":"stop"}]}"#
        } else if messages.count == 6, messages[4]["tool_call_id"] as? String == "task-id",
                  messages[5]["tool_call_id"] as? String == "note-id",
                  (messages[5]["content"] as? String)?.contains("尚未执行") == true {
            reply = #"data: {"choices":[{"delta":{"content":"请核对两项提案。"},"finish_reason":"stop"}]}"#
        } else if messages.count == 1 && names.contains("current_time") && names.contains("create_note") {
            reply = #"""
            data: {"choices":[{"delta":{"reasoning_content":"reason","tool_calls":[{"index":0,"id":"time-id","type":"function","function":{"name":"current_time","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}
            data: [DONE]
            """#
        } else if messages.count == 3, messages[1]["role"] as? String == "assistant",
                  messages[1]["reasoning_content"] as? String == "reason",
                  messages[1]["tool_calls"] != nil, messages[2]["role"] as? String == "tool",
                  messages[2]["tool_call_id"] as? String == "time-id",
                  (messages[2]["content"] as? String)?.contains("T") == true,
                  names.contains("create_task") {
            reply = #"""
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"task-id","type":"function","function":{"name":"create_task","arguments":"{\"title\":\"回访"}},{"index":1,"id":"note-id","type":"function","function":{"name":"create_note","arguments":"{\"body\":\"会议"}}]}}]}
            data: {"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"纪要\"}"}},{"index":0,"function":{"arguments":"客户\",\"day\":\"2032-02-29\"}"}}]},"finish_reason":"tool_calls"}]}
            data: [DONE]
            """#
        } else {
            code = 500
            reply = ""
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func gateway(_ model: String) throws -> Magpie {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ToolGateway.self]
    return try Magpie(model: model, session: URLSession(configuration: config))
}

private func finishedRun(_ service: any BotServing, input: String) async throws -> BotRun {
    let run = BotRun(job: BotProfile.primary, text: input)
    try await service.perform(.send(run))
    let deadline = ContinuousClock.now + .seconds(8)
    repeat {
        let rows = try await service.history(job: run.job, query: "", before: nil)
        if let row = rows.first(where: { $0.id == run.id && !$0.active }) { return row }
        try await Task.sleep(for: .milliseconds(15))
    } while .now < deadline
    throw WorkspaceError.unavailable
}

@Test @MainActor func assistantNewAndQuickChatsDoNotRequireSelectingAnAssistant() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: gateway("continue"), embedding: nil)
    let service = try #require(workspace.assistant)
    _ = try await service.connect()
    let desk = AssistantDesk(workspace: workspace, service: service)
    desk.visible = true
    var book = BotBook()
    let other = BotProfile(name: "专用助手")
    book.bots.append(other)
    book.jobs.append(BotJob(id: other.id, bot: other.id, name: "已有工作"))
    try await desk.save(book)
    desk.select(other.id)
    let quick = desk.quickTarget
    #expect(quick.id != other.id && quick.bot == BotProfile.primary)
    desk.newChat()
    await desk.reload()
    #expect(desk.composingNew && desk.sheet == nil && desk.jobs.count == 2)
    #expect(desk.job.id != quick.id && desk.job.bot == BotProfile.primary)
    let draft = desk.job
    let quickView = NSHostingView(rootView: QuickAssistant(desk: desk, dismiss: {}).recallAppearance())
    #expect(quickView.fittingSize.width <= 621)
    for target in [draft, quick] {
        let input = desk.inputFor(target.id, quick: target.id == quick.id)
        #expect(input.mode == .chat)
        input.mode = .assist
        input.text = "核对材料 " + target.name
        input.send(to: desk, job: target.id, completion: {})
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            let rows = try await service.history(job: target.id, query: "", before: nil)
            if !input.busy && rows.first?.active == false { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await desk.reload()
        let result = try #require(try await service.history(job: target.id, query: "", before: nil).first)
        #expect(result.status == .done && result.result == "核对完毕。")
        #expect(input.mode == .assist)
        #expect(desk.jobs.contains { $0.temporary && $0.id == target.id && $0.name == result.text })
    }
    #expect(desk.quickTarget.id != quick.id && desk.selected == draft.id && !desk.composingNew)
    #expect(try await service.history(job: other.id, query: "", before: nil).isEmpty)
    await #expect(throws: WorkspaceError.self) {
        try await service.perform(.sendTemporary(BotRun(job: UUID(), text: "  ")))
    }
    #expect(try await service.snapshot().book.jobs.count == 4)
    await service.shutdown()
}

@Test func assistantNativeCallsSurviveRestartAndCommitExactlyOnce() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "tools.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file, ai: gateway("tools"), embedding: nil)
    let original = try #require(workspace.assistant)
    _ = try await original.connect()
    let run = try await finishedRun(original, input: "整理会议纪要，再安排回访")
    await original.shutdown()
    #expect(run.status == .question)
    #expect(run.toolCards.map(\.action) == [.clock, .task(title: "回访客户", day: "2032-02-29"),
                                           .note(title: "", body: "会议纪要")])
    #expect(try await workspace.search("回访客户").isEmpty)
    #expect(try await workspace.search("会议纪要").isEmpty)
    let reopened = try Composition.assemble(Composition.builtins, file: file, ai: gateway("search"), embedding: nil)
    let service = try #require(reopened.assistant)
    let restored = try #require(try await service.history(job: run.job, query: "", before: nil).first)
    try #require(restored.toolCards.count == 3)
    let task = restored.toolCards[1]
    let note = restored.toolCards[2]
    let invalid = BotCommand.resolveTool(run: run.id, tool: task.id, accepting: .note(title: "", body: "禁止替换类型"))
    await #expect(throws: WorkspaceError.conflict) { try await service.perform(invalid) }
    #expect(try await reopened.search("禁止替换类型").isEmpty)

    let confirm = BotCommand.resolveTool(run: run.id, tool: task.id, accepting: task.action)
    let successes = await withTaskGroup(of: Bool.self) { group in
        for engine in [original, service] {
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
    let rows = try await reopened.search("回访客户")
    #expect(rows.count == 1 && rows.first?.day == "2032-02-29")
    try await service.perform(.resolveTool(run: run.id, tool: note.id,
                                           accepting: .note(title: "复盘", body: "修订后的会议纪要")))
    let written = try #require(try await reopened.search("修订后的会议纪要").first)
    let latest = try #require(try await original.history(job: run.job, query: "", before: nil).first)
    #expect(latest.status == .done && latest.read)
    #expect(latest.toolCards.last?.record == written.id)
    #expect(written.title == "复盘")
    _ = try await service.connect()
    let found = try await finishedRun(service, input: "查资料：会议纪要")
    #expect(found.toolCards.first?.matches.first?.id == written.id)
    #expect(!found.result.contains("修订后的"))
    await service.shutdown()
}

@Test func assistantGatewayRejectsIncompleteStreamsAndFallsBackToText() async throws {
    for model in ["truncated", "fallback"] {
        let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: gateway(model), embedding: nil)
        let service = try #require(workspace.assistant)
        _ = try await service.connect()
        let result = try await finishedRun(service, input: "整理工作")
        #expect(result.toolCards.isEmpty)
        if model == "fallback" {
            #expect(result.status == .done && result.result.contains("普通回答"))
        } else { #expect(result.status == .failed) }
        await service.shutdown()
    }
}

@Test @MainActor func assistantToolCardsAreEditableAtCompactWidthsAndDeclineIsFinal() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: gateway("tools"), embedding: nil)
    let service = try #require(workspace.assistant)
    let desk = AssistantDesk(workspace: workspace, service: service)
    _ = try await service.connect()
    let result = try await finishedRun(service, input: "帮我安排后续工作")
    #expect(result.result.contains("核对两项"))
    try #require(result.toolCards.count == 3)
    for tool in result.toolCards.dropFirst() {
        #expect(tool.state == .pending)
        let card = AssistantToolCard(desk: desk, run: result, tool: tool, open: { _ in }, refresh: {})
        let host = NSHostingView(rootView: card.frame(width: 360).recallAppearance())
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width <= 361 && host.fittingSize.height > 40)
        try await service.perform(.resolveTool(run: result.id, tool: tool.id, accepting: nil))
        await #expect(throws: WorkspaceError.conflict) {
            try await service.perform(.resolveTool(run: result.id, tool: tool.id, accepting: tool.action))
        }
    }
    #expect(try await workspace.search("回访客户").isEmpty)
    #expect(try await workspace.search("会议纪要").isEmpty)
    await service.shutdown()
}

private struct RoutedConversation: ConversationModelRouting {
    var modelSetting: ModelSetting? {
        ModelSetting(key: "test.model", label: "测试模型", defaultValue: "fallback") { ["conversation", "fallback"] }
    }

    func generate(_ text: String) async throws -> String { throw WorkspaceError.unavailable }

    func conversationModel(id: String?) throws -> any ConversationModel {
        try gateway(id ?? "fallback")
    }
}

@Test @MainActor func assistantConversationSendsRolesWithoutToolsAndKeepsMode() async throws {
    let workspace = try Composition.assemble([], file: nil, ai: RoutedConversation(), embedding: nil)
    let service = try #require(workspace.assistant)
    _ = try await service.connect()
    let desk = AssistantDesk(workspace: workspace, service: service)
    desk.newChat()
    let job = desk.job.id
    desk.input.modelID = "conversation"
    for question in ["第一问", "追问"] {
        let input = desk.input
        #expect(input.mode == .chat)
        input.text = question
        input.send(to: desk, job: job) {}
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            let row = try await service.history(job: job, query: "", before: nil).first
            if !input.busy, row?.text == question, row?.active == false { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let row = try #require(try await service.history(job: job, query: "", before: nil).first)
        #expect(row.text == question && row.result == "[重要]第一答" && !row.important)
        #expect(row.modelID == "conversation" && input.modelID == "conversation")
        #expect(row.status == .done && row.toolCards.isEmpty && input.mode == .chat)
    }
    desk.newChat()
    #expect(desk.input.modelID == nil)
    #expect(desk.inputFor(job, quick: false).modelID == "conversation")
    await service.shutdown()
}

@Test @MainActor func assistantComposerFitsModelAndModeAtCompactWidths() throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble([], file: nil, ai: RoutedConversation(), embedding: nil)
    let desk = AssistantDesk(workspace: workspace, service: try #require(workspace.assistant))
    desk.input.modelID = String(repeating: "long/model-name", count: 8)
    for mode in [BotMode.chat, .investigate, .assist] {
        desk.input.mode = mode
        for width: CGFloat in [360, 520, 760] {
            let composer = BotComposer(desk: desk, input: desk.input, job: desk.job, compact: width < 520) {}
            let host = NSHostingView(rootView: composer.frame(maxWidth: width).recallAppearance())
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width <= width + 1)
            #expect((40...280).contains(host.fittingSize.height))
        }
    }
}
