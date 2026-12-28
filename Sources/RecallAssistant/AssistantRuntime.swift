import Foundation
import GRDB
import RecallContracts
import RecallPlatform

/// State and process handles never cross job or lease boundaries.
struct AssistantRuntime {
    let work: Assignment
    let processes = AssistantProcesses()
    private(set) var items = [BotTool]()
    private(set) var references = [String: BotFile]()
    private(set) var history = [ToolExchange]()
    private(set) var activity = BotActivity()
    private var calls = 0
    private var repeatedRounds = 0
    private var previousBatch = [BotTool]()
    private let deadline = ContinuousClock.now + .seconds(480)
    private(set) var pauseReason: String?

    init(_ work: Assignment) {
        self.work = work
        if work.run.localFolder == nil {
            for run in work.history where !run.remote && !run.automatic && !run.sharesNames && !run.sharesText {
                for tool in run.toolCards {
                    for file in tool.files ?? [] { references[file.id] = file }
                }
            }
        }
    }

    private var budgetLimit: String? {
        if .now >= deadline { return "本次执行已用满 8 分钟。" }
        if calls >= 80 { return "本次已调用 80 次工具。" }
        if history.count >= 32 { return "本次已执行 32 轮。" }
        if repeatedRounds >= 3 { return "连续重复同一组操作，未获得新进展。" }
        return nil
    }

    mutating func run(model: any ToolCalling, request: WritingRequest, service: AssistantService,
                      stream: @escaping @Sendable (String) async -> Void) async throws -> (String, [BotTool]) {
        let policy = ToolRegistry(run: work.run)
        var reminders = 0
        while true {
            try Task.checkCancellation()
            if !history.isEmpty { try await service.store.authorize(work, now: .now) }
            let limit = budgetLimit
            if let limit, !history.isEmpty {
                history[history.count - 1].guidance = limit + " 本轮仅汇总已查证的结果、未完成事项和原因。不要承诺接下来会执行。"
            }
            let functions = limit != nil ? [] : await service.enabledFunctions.filter(policy.permits)
            let turn = try await model.respond(request, functions: functions.map(\.definition),
                                               history: history, onChunk: stream)
            try Task.checkCancellation()
            if turn.calls.isEmpty {
                guard turn.text.utf8.count <= 65536,
                      !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !items.isEmpty else {
                    throw WorkspaceError.invalid(L10n.text("模型返回的文字为空或过长。"))
                }
                let unfinished = activity.steps.contains { $0.state == .running || $0.state == .pending }
                let waiting = items.contains { $0.state == .pending } || AssistantReply(turn.text).question
                if !waiting, unfinished, limit == nil, reminders < 2 {
                    reminders += 1
                    history.append(ToolExchange(turn: turn, outputs: [], guidance:
                        "计划仍有未完成步骤。现在调用工具执行下一步，遇到局部失败先处理其他部分。已完成时用 update_plan 核对并更新各步，再给结论。确实需要用户决定时用[需要你]说明。"))
                    activity.current = "继续执行未完成的步骤"
                    await service.publish(activity, for: work)
                    continue
                }
                if !waiting {
                    if unfinished { pauseReason = limit ?? "模型停止调用工具，计划仍有未完成的步骤。" }
                    else if activity.steps.isEmpty { pauseReason = limit }
                }
                return (turn.text, items)
            }
            guard limit == nil, turn.calls.count <= 6, Set(turn.calls.map(\.id)).count == turn.calls.count else {
                throw WorkspaceError.invalid(L10n.text("工具调用重复或过多，请分次交办。"))
            }
            let actions = try turn.calls.map { call in
                guard let function = functions.first(where: { $0.rawValue == call.name }) else {
                    throw WorkspaceError.invalid(L10n.text("模型请求了不可用的工具，请检查本次授权。"))
                }
                return try function.parse(call)
            }
            let previous = items.count
            var outputs = [String]()
            for action in actions {
                try Task.checkCancellation()
                if budgetLimit != nil {
                    outputs.append("执行预算已用完，请根据已有结果总结。")
                    continue
                }
                calls += 1
                try await service.store.authorize(work, now: .now)
                if let existing = items.first(where: { $0.action == action && $0.state == .pending }) {
                    outputs.append(existing.observation)
                    continue
                }
                outputs.append(try await dispatch(action, service: service))
            }
            let batch = Array(items.dropFirst(previous))
            let repeated = batch.count == previousBatch.count && zip(batch, previousBatch).allSatisfy { item, previous in
                if case .process(.output, _) = item.action { return false }
                return previous.action == item.action && previous.state == item.state && previous.receipt == item.receipt
            }
            previousBatch = batch
            repeatedRounds = repeated ? repeatedRounds + 1 : 0
            if !repeated { reminders = 0 }
            history.append(ToolExchange(turn: turn, outputs: outputs))
            if repeatedRounds == 2 {
                history[history.count - 1].guidance = "这些操作已经执行过，请换一种查证方式或处理其他步骤。"
            }
        }
    }

    private mutating func dispatch(_ action: BotAction, service: AssistantService) async throws -> String {
        let start = Date()
        let work = self.work
        activity.current = action.title
        activity.output = ""
        await service.publish(activity, for: work)
        var item: BotTool
        do {
            item = try await service.prepareTool(action, run: work.run, references: references, proposals: items,
                                                 processes: processes) { output in
                await service.publishCommand(output, for: work, title: action.title)
            }
            if case .trash = action, let target = item.files?.first,
               items.contains(where: { $0.state == .pending && $0.files?.first?.url == target.url }) {
                throw WorkspaceError.invalid(L10n.text("该对象已有操作等待确认。"))
            }
            if case .file(let op, _) = action, work.run.executionMode == .create, op.creates {
                item = try await service.store.create(item, work: work)
            }
            if case .plan(let steps) = action { activity.steps = steps }
            for file in item.files ?? [] { references[file.id] = file }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            item = BotTool(action)
            item.state = .failed
            let message = (error as? WorkspaceError)?.errorDescription ?? L10n.text("工具执行失败。")
            item.receipt = "未执行成功 · " + message
        }
        item.started = start
        item.duration = Date().timeIntervalSince(start)
        items.append(item)
        activity.current = ""
        let marker = item.state == .failed ? "失败" : (item.state == .pending ? "待确认" : "完成")
        activity.recent.append(action.title + " · " + marker)
        await service.publish(activity, for: work)
        return item.output(for: work.run)
    }
}

extension AssistantStore {
    /// Persist preauthorized creations while retaining the worker's lease.
    /// A later cancellation or model failure must not hide a completed action.
    func create(_ item: BotTool, work: Assignment) async throws -> BotTool {
        try await storage.write { db in
            guard var run = try Self.read(db, "WHERE id=? AND attempt=?", [work.run.id.uuidString, work.token]).first,
                  run.executionMode == .create, run.status == .running,
                  case .file(let op, _) = item.action, op.creates else { throw CancellationError() }
            try Task.checkCancellation()
            var completed = item
            completed.directoryIdentity = try AssistantFiles.apply(item, in: run)
            completed.state = .completed
            completed.receipt = "已按本次授权执行 · " + op.title
            run.tools = run.toolCards + [completed]
            try db.execute(sql: "UPDATE assistant_runs SET body=? WHERE id=? AND attempt=?",
                           arguments: [try JSONEncoder().encode(run), run.id.uuidString, work.token])
            return completed
        }
    }
}
