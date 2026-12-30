import Foundation
import RecallContracts

/// State and process handles never cross job or lease boundaries.
struct AssistantRuntime {
    private(set) var tools: ToolSession
    private var work: Assignment { tools.work }
    private var service: AssistantService { tools.service }
    private(set) var items = [BotTool]()
    private(set) var history = [ToolExchange]()
    private(set) var activity = BotActivity()
    private var calls = 0
    private var repeatedRounds = 0
    private let deadline = ContinuousClock.now + .seconds(480)
    private(set) var pauseReason: String?

    init(work: Assignment, service: AssistantService) {
        tools = ToolSession(work: work, service: service)
    }

    private var budgetLimit: String? {
        if .now >= deadline { return "本次执行已用满 8 分钟。" }
        if calls >= 80 { return "本次已调用 80 次工具。" }
        if history.count >= 32 { return "本次已执行 32 轮。" }
        if repeatedRounds >= 3 { return "连续重复同一组操作，未获得新进展。" }
        return nil
    }

    mutating func run(model: any ToolCalling,
                      stream: @escaping @Sendable (String) async -> Void) async throws -> (String, [BotTool]) {
        let request = try await ConversationContext.prepare(work, materials: work.run.materials, resources: tools.resources)
        var reminders = 0
        while true {
            try Task.checkCancellation()
            try await service.store.authorize(work, now: .now)
            let limit = budgetLimit
            if let limit, !history.isEmpty {
                history[history.count - 1].guidance = limit + " 本轮仅汇总已查证的结果、未完成事项和原因。不要承诺接下来会执行。"
            }
            let functions = limit == nil ? tools.functions : []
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
                        "计划仍有未完成步骤。请核实实际进度，继续执行或说明阻碍。"))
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
            let actions = try tools.parse(turn.calls, available: functions)
            let previous = items.count
            var outputs = [String]()
            for invocation in actions {
                try Task.checkCancellation()
                if budgetLimit != nil {
                    outputs.append("执行预算已用完，请根据已有结果总结。")
                    continue
                }
                calls += 1
                try await service.store.authorize(work, now: .now)
                if let existing = items.first(where: { $0.action == invocation.action && $0.state == .pending }) {
                    outputs.append(existing.observation)
                    continue
                }
                outputs.append(try await dispatch(invocation))
            }
            let polling = items.dropFirst(previous).contains(where: \.isPolling)
            let repeated = !polling && history.last?.matches(turn.calls, outputs: outputs) == true
            repeatedRounds = repeated ? repeatedRounds + 1 : 0
            if !repeated { reminders = 0 }
            history.append(ToolExchange(turn: turn, outputs: outputs))
            if repeatedRounds == 2 {
                history[history.count - 1].guidance = "这些操作已经执行过，请换一种查证方式或处理其他步骤。"
            }
        }
    }

    private mutating func dispatch(_ invocation: ToolInvocation) async throws -> String {
        let action = invocation.action
        let start = Date()
        let work = self.work
        let service = self.service
        activity.current = action.title
        activity.output = ""
        await service.publish(activity, for: work)
        var item: BotTool
        do {
            item = try await tools.execute(invocation, previous: items) { output in
                await service.publishCommand(output, for: work, title: action.title)
            }
            if let steps = item.planSteps { activity.steps = steps }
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

private extension ToolExchange {
    /// The model assigns new call IDs each turn. Compare arguments without persisting them in cards.
    func matches(_ calls: [ModelCall], outputs: [String]) -> Bool {
        guard self.outputs == outputs, turn.calls.count == calls.count else { return false }
        return zip(turn.calls, calls).allSatisfy { previous, current in
            guard previous.name == current.name else { return false }
            if previous.arguments == current.arguments { return true }
            let decoder = JSONDecoder()
            guard let lhs = try? decoder.decode(Values.self, from: Data(previous.arguments.utf8)),
                  let rhs = try? decoder.decode(Values.self, from: Data(current.arguments.utf8)) else { return false }
            return lhs == rhs
        }
    }
}
