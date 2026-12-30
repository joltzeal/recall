import Foundation
import GRDB
import RecallContracts
import RecallPlatform

enum AssistantFunction: Equatable, Sendable {
    case observation(CollaborationTool)
    case search, task, note, reminder, disk, clock, command, inspect, trash, plan
    case file(BotFileOperation)
    case process(BotProcessOperation)

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.rawValue == rhs.rawValue }

    static let allCases: [Self] = [.search, .task, .note, .reminder, .disk, .clock, .command, .inspect, .trash, .plan]
        + BotFileOperation.allCases.map(Self.file) + BotProcessOperation.allCases.map(Self.process)

    var rawValue: String {
        switch self {
        case .observation(let tool): tool.name
        case .search: "search_workspace"
        case .task: "create_task"
        case .note: "create_note"
        case .reminder: "set_reminder"
        case .disk: "check_disk_space"
        case .clock: "current_time"
        case .command: "run_system_command"
        case .inspect: "inspect_files"
        case .trash: "propose_trash"
        case .plan: "update_plan"
        case .file(let op): op.rawValue
        case .process(let op): op.rawValue
        }
    }

    var definition: ModelFunction {
        switch self {
        case .observation(let tool):
            ModelFunction(tool.name, tool.description, fields: tool.arguments, required: tool.required.sorted())
        case .plan:
            ModelFunction(rawValue, L10n.text("多步任务开始与进展时提交完整计划，按实际进展调整。每行一项。"),
                          fields: ["steps": L10n.text("每行用 pending、running、done 或 skipped 开头，空格后写步骤描述，最多 16 行")],
                          required: ["steps"])
        case .file(let op): op.definition
        case .process(let op): op.definition
        case .search:
            ModelFunction(rawValue, L10n.text("查找工作台记录，结果仅在本机展示，由用户选择后再发送。"),
                          fields: ["query": L10n.text("检索关键词")], required: ["query"])
        case .task:
            ModelFunction(rawValue, L10n.text("提交待办供用户确认，每件事一条。相对日期先查询 current_time。"),
                          fields: ["title": L10n.text("待办内容"), "day": L10n.text("计划日 YYYY-MM-DD，无日期时省略")], required: ["title"])
        case .note:
            ModelFunction(rawValue, L10n.text("提交新笔记供用户确认。"),
                          fields: ["title": L10n.text("标题"), "body": L10n.text("笔记全文")], required: ["body"])
        case .reminder:
            ModelFunction(rawValue, L10n.text("提交一次性提醒供用户确认。相对时间先查询 current_time。"),
                          fields: ["message": L10n.text("提醒内容"), "at": L10n.text("ISO 8601 日期时间，含秒和时区偏移")],
                          required: ["message", "at"])
        case .disk:
            ModelFunction(rawValue, L10n.text("读取这台 Mac 的系统盘可用空间和总容量。"))
        case .command:
            ModelFunction(rawValue, "Run a read-only system command. See inspect_environment for options.",
                          fields: ["name": L10n.text("命令名"), "argument": L10n.text("方括号内的一种完整选项，无参数时省略")], required: ["name"])
        case .inspect:
            ModelFunction(rawValue, L10n.text("枚举一层文件并统计实际分配的字节数，可用返回的目录编号继续深入。时间为最近修改时间，递归时含子项。每页 16 项。"),
                          fields: ["scope": L10n.text("目录编号或 ") + AssistantFiles.locations + L10n.text("，用户选择目录时可用 selected"),
                                   "match": L10n.text("可选，按本层名称包含的文字筛选，例如文件扩展名。仅本机匹配"),
                                   "order": L10n.text("largest（默认）、oldest、newest"),
                                   "recursive": L10n.text("true 递归计算目录占用，false（默认）快速列出"),
                                   "offset": L10n.text("从 0 开始的十进制分页位置")], required: ["scope"])
        case .trash:
            ModelFunction(rawValue, L10n.text("提议将已查明的单个对象移入废纸篓。只可引用标记为可提案的编号，可连续提交多项供用户批量确认。"),
                          fields: ["ref": L10n.text("inspect_files 返回的完整编号"), "reason": L10n.text("依据、用途和可能影响，有疑问说明风险")],
                          required: ["ref", "reason"])
        case .clock:
            ModelFunction(rawValue, L10n.text("查询本地日期、时间、星期和时区，用于计算相对日期。"))
        }
    }

    func available(in workspace: Workspace, disabled: Set<String>) -> Bool {
        switch self {
        case .search: return !disabled.contains("search")
        case .task, .note:
            guard let owner = workspace.feature(self == .task ? .tasks : .notes),
                  owner.writer is any TransactionalRecordWriter else { return false }
            return !disabled.contains("draft." + owner.id.value)
        default: return true
        }
    }

    func parse(_ call: ModelCall) throws -> ToolInvocation {
        let schema = definition
        guard call.arguments.utf8.count <= 65536,
              let fields = try? JSONDecoder().decode(Values.self, from: Data(call.arguments.utf8)),
              fields.keys.allSatisfy({ schema.fields[$0] != nil }),
              schema.required.allSatisfy({ fields[$0] != nil }) else {
            throw WorkspaceError.invalid(L10n.text("工具参数不完整或包含未知字段，请重试。"))
        }
        let action: BotAction
        switch self {
        case .observation(let tool):
            guard tool.accepts(fields) else { throw WorkspaceError.unavailable }
            return ToolInvocation(action: .observation(name: tool.name, title: tool.title)) {
                guard case .text(let text) = try await tool.call(fields) else { throw WorkspaceError.unavailable }
                return ContextManager.fit(text, bytes: 16384)
            }
        case .file(let op): action = .file(op, fields)
        case .process(let op): action = .process(op, fields)
        case .plan: action = .plan(try BotPlanStep.parse(fields["steps"] ?? ""))
        case .task: action = .task(title: fields["title"] ?? "", day: fields["day"] ?? "")
        case .note: action = .note(title: fields["title"] ?? "", body: fields["body"] ?? "")
        case .reminder:
            guard let value = fields["at"], let date = try? Date(value, strategy: .iso8601) else {
                throw WorkspaceError.invalid(L10n.text("提醒时间缺少日期、时刻或时区，请重新指定。"))
            }
            action = .reminder(message: fields["message"] ?? "", date: date)
        case .search: action = .search(query: fields["query"] ?? "")
        case .command: action = .command(name: fields["name"] ?? "", argument: fields["argument"] ?? "")
        case .inspect:
            guard let recursive = Bool(fields["recursive"] ?? "false"),
                  let offset = Int(fields["offset"] ?? "0"), (0...50_000).contains(offset),
                  let scope = fields["scope"], scope.utf8.count <= 32,
                  (fields["match"]?.utf8.count ?? 0) <= 256,
                  ["largest", "oldest", "newest"].contains(fields["order"] ?? "largest") else {
                throw WorkspaceError.invalid(L10n.text("目录统计参数无效。"))
            }
            action = .inspect(scope: scope, order: fields["order"] ?? "largest", recursive: recursive,
                              offset: offset, match: fields["match"])
        case .trash: action = .trash(ref: fields["ref"] ?? "", reason: fields["reason"] ?? "")
        case .disk: action = .disk
        case .clock: action = .clock
        }
        try action.validate()
        return ToolInvocation(action: action)
    }
}

struct ToolInvocation: Sendable {
    let action: BotAction
    var read: (@Sendable () async throws -> String)?
}

extension BotAction {
    var function: AssistantFunction? {
        switch self {
        case .observation: nil
        case .file(let op, _): .file(op)
        case .process(let op, _): .process(op)
        case .plan: .plan
        case .task: .task
        case .note: .note
        case .reminder: .reminder
        case .search: .search
        case .disk: .disk
        case .clock: .clock
        case .inspect: .inspect
        case .trash: .trash
        case .command: .command
        }
    }

    func validate() throws {
        func check(_ text: String, limit: Int) throws {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= limit else {
                throw WorkspaceError.invalid(L10n.text("请检查%@的内容，不能为空或过长。", "\(title)"))
            }
        }
        switch self {
        case let .task(title, day):
            try check(title, limit: 4096)
            guard day.isEmpty || LocalDay.date(day) != nil else { throw WorkspaceError.invalid(L10n.text("待办日期无效。")) }
        case let .note(title, body):
            try check(body, limit: 48000)
            guard title.utf8.count <= 512 else { throw WorkspaceError.invalid(L10n.text("笔记标题过长。")) }
        case let .reminder(message, date):
            try check(message, limit: 4096)
            guard date > .now else { throw WorkspaceError.invalid(L10n.text("请选择未来的提醒时间。")) }
        case let .search(query): try check(query, limit: 512)
        case .trash(_, let reason): try check(reason, limit: 1200)
        case .file(let op, let fields):
            if op.writes { try check(fields["reason"] ?? "", limit: 1200) }
        case .observation, .disk, .clock, .command, .inspect, .plan, .process: break
        }
    }
}

extension BotRun {
    mutating func showTools(_ items: [BotTool]) {
        tools = items
        telegramConnection = nil
        important = items.contains { $0.state == .pending }
        status = important ? .question : .done
        guard hasToolAnswer != true else { return }
        result = items.map { item in
            switch item.state {
            case .pending:
                return item.action == .disk ? L10n.text("请确认检查这台 Mac 的系统盘空间。") : L10n.text("待确认 · ") + item.action.title
            case .completed, .declined, .failed: return item.receipt
            }
        }.joined(separator: "\n")
    }
}

extension AssistantService {
    nonisolated var enabledFunctions: [AssistantFunction] {
        let disabled = AssistantEnvironment.disabledTools
        return AssistantFunction.allCases.filter { $0.available(in: workspace, disabled: disabled) }
    }

    func prepareTool(_ action: BotAction, run: BotRun, references: [String: BotFile], proposals: [BotTool],
                     processes: AssistantProcesses, progress: @escaping @Sendable (String) async -> Void) async throws -> BotTool {
        try Task.checkCancellation()
        try action.validate()
        guard let function = action.function, ToolRegistry(run: run).permits(function),
              enabledFunctions.contains(function) else {
            throw WorkspaceError.invalid(L10n.text("工具已停用或不可用。"))
        }
        var item = BotTool(action)
        switch action {
        case .observation: throw WorkspaceError.conflict
        case .file(let op, let fields):
            return try await AssistantFiles.prepare(op, fields: fields, run: run, references: references, proposals: proposals)
        case .process(let op, let fields):
            item.receipt = try await op.execute(fields, run: run, references: references, pool: processes, progress: progress)
            item.state = .completed
        case .plan:
            item.receipt = L10n.text("计划已更新。")
            item.state = .completed
        case .search(let query):
            let matches = try await workspace.assistantSearch(query)
            item.matches = matches.prefix(8).map { BotTool.Match(id: $0.id, title: String($0.title.prefix(120))) }
            if matches.isEmpty { item.receipt = L10n.text("工作台没有匹配的资料。") }
            else if matches.count > item.matches.count { item.receipt = L10n.text("找到 %@ 条资料，展示前 8 条。", "\(matches.count)") }
            else { item.receipt = L10n.text("找到 %@ 条资料。", "\(matches.count)") }
            item.state = .completed
        case .clock:
            var style = Date.ISO8601FormatStyle()
            style.timeZone = .current
            let now = Date()
            item.receipt = now.formatted(style) + " " + now.formatted(.dateTime.weekday(.wide))
            item.state = .completed
        case .disk:
            item.receipt = try AssistantEnvironment.diskSpace()
            item.state = .completed
        case let .command(name, argument):
            item.receipt = try await AssistantEnvironment.runCommand(name, arguments: argument.split(separator: " ").map(String.init), timeout: 15, progress: progress)
            item.state = .completed
        case let .inspect(scope, order, recursive, offset, match):
            if run.folderIdentity != nil { _ = try AssistantFiles.authorizedRoot(run) }
            let (summary, files) = try await AssistantFiles.inspect(scope: scope, selected: run.localFolder, references: references,
                                                                   order: order, recursive: recursive, offset: offset, match: match)
            item.files = files
            item.receipt = summary
            item.state = .completed
        case .trash(let ref, _):
            item.files = [try AssistantFiles.candidate(ref, in: references)]
        case .task, .note, .reminder: break
        }
        return item
    }
}

extension BotTool {
    var isPolling: Bool {
        if case .process(.output, _) = action { return true }
        return false
    }

    var planSteps: [BotPlanStep]? {
        if case .plan(let steps) = action, state == .completed { return steps }
        return nil
    }

    var contextSummary: String {
        if case .observation = action { return action.title }
        if case let .trash(ref, _) = action { return action.title + " " + ref + " " + observation }
        return action.title + " " + observation
    }

    func output(for run: BotRun) -> String {
        if case .inspect = action, run.sharesNames {
            let entries = (files ?? []).map { $0.summary + " " + $0.url.lastPathComponent.debugDescription }
            return ([receipt] + entries).joined(separator: "\n")
        }
        if case .file(let op, _) = action, !op.writes, run.sharesText { return receipt }
        return observation
    }

    var observation: String {
        switch action {
        case .inspect:
            return ([receipt] + (files ?? []).map(\.summary)).joined(separator: "\n")
        case .observation, .command, .search, .disk, .clock, .process, .plan: return receipt
        case .file(let op, _) where !op.writes: return L10n.text("正文工具已结束。")
        case .file where state == .completed: return receipt
        case .trash, .task, .note, .reminder, .file:
            switch state {
            case .pending: return "等待用户在本机确认，尚未执行。请总结建议，不要重复提案。"
            case .declined: return L10n.text("用户已取消。")
            case .failed: return receipt
            case .completed: return L10n.text("用户已确认并执行。")
            }
        }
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
