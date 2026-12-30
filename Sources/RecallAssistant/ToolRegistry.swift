import Foundation
import RecallContracts
import RecallPlatform

/// The same policy filters model declarations, dispatch and persisted approvals.
struct ToolRegistry {
    let run: BotRun

    var scope: String {
        var description = run.executionMode.rawValue
        if run.localFolder != nil {
            description += " · selected"
            if run.sharesNames { description += " · 已授权文件名" }
            if run.sharesText { description += " · 已授权文本片段" }
        }
        if run.executionMode.allowsProposals {
            description += run.executionMode == .create ? " · 仅新建免确认" : " · 写入须确认"
        }
        return description
    }

    func permits(_ tool: AssistantFunction) -> Bool {
        let mode = run.executionMode
        guard mode != .chat else { return false }
        switch tool {
        case .file(let op):
            guard run.localFolder != nil, run.folderIdentity != nil else { return false }
            if op.writes && !mode.allowsProposals { return false }
            return op.writes && op != .edit || run.sharesText
        case .task, .note, .reminder, .trash: return mode.allowsProposals
        case .observation, .clock, .disk, .inspect, .search, .plan, .process, .command: return true
        }
    }
}

extension BotFileOperation {
    var definition: ModelFunction {
        let ref = "本轮 inspect_files 得到的文件编号"
        let path = "所选文件夹内的相对路径，含新名称。请先为缺少的父目录提交 create_directory"
        let reason = "操作依据和影响"
        let range = ["ref": ref, "start": "从第几行开始，默认 1", "limit": "最多返回多少行，默认 80，最大 200"]
        switch self {
        case .read:
            return ModelFunction(rawValue, "读取 UTF-8 文本片段，返回行号和正文。", fields: range, required: ["ref"])
        case .search:
            var fields = range
            fields["query"] = "文字关键词"
            return ModelFunction(rawValue, "在文本中搜索并返回匹配行。", fields: fields, required: ["ref", "query"])
        case .compare:
            return ModelFunction(rawValue, "比较两个文本，返回首处差异。", fields: ["ref": ref, "other": ref], required: ["ref", "other"])
        case .write:
            return ModelFunction(rawValue, "新建 UTF-8 文本，已有文件不可覆盖。支持 txt md csv tsv json jsonl log yaml xml srt vtt。",
                                 fields: ["path": path, "content": "文件全文", "reason": reason], required: ["path", "content", "reason"])
        case .edit:
            return ModelFunction(rawValue, "提议精确替换一处原文，用户查看差异后确认。先读取原文。",
                                 fields: ["ref": ref, "old": "唯一的原文片段", "new": "替换文字", "reason": reason],
                                 required: ["ref", "old", "new", "reason"])
        case .move, .copy:
            return ModelFunction(rawValue, title + "，目标不可覆盖。移动也可用于改名。",
                                 fields: ["ref": ref, "path": path, "reason": reason], required: ["ref", "path", "reason"])
        case .directory:
            return ModelFunction(rawValue, "新建一级文件夹。", fields: ["path": path, "reason": reason], required: ["path", "reason"])
        }
    }
}

extension BotProcessOperation {
    var definition: ModelFunction {
        switch self {
        case .environment: ModelFunction(rawValue, "列出可执行的系统程序、参数范围和运行限制。")
        case .run, .start:
            ModelFunction(rawValue, self == .run ? "运行只读系统命令并获取结果。先查 inspect_environment。"
                          : "在本次交办中启动只读系统命令，返回进程编号。结束回答前读取输出，剩余进程会自动停止。",
                          fields: ["name": "程序名", "argv": #"参数数组的 JSON 字符串，例如 ["-k","/"]"#,
                                   "ref": "仅 run_command 读取获授权的文本时填入文件编号作为标准输入",
                                   "timeout": "超时秒数，1 到 60，默认 15"], required: ["name"])
        case .output, .stop:
            ModelFunction(rawValue, title, fields: ["id": "本轮 start_process 返回的进程编号"], required: ["id"])
        }
    }

    func execute(_ fields: Values, run: BotRun, references: [String: BotFile], pool: AssistantProcesses,
                 progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        switch self {
        case .environment:
            return AssistantEnvironment.commandOptions(files: run.sharesText)
        case .output, .stop:
            return try await pool.output(fields["id"] ?? "", stop: self == .stop)
        case .run, .start:
            guard let name = fields["name"], let timeout = Int(fields["timeout"] ?? "15"), (1...60).contains(timeout),
                  let argv = try? JSONDecoder().decode([String].self, from: Data((fields["argv"] ?? "[]").utf8)) else {
                throw WorkspaceError.invalid(L10n.text("请提供有效的参数数组和超时时间。"))
            }
            if self == .run {
                let input = try fields["ref"].map { try AssistantFiles.commandInput($0, run: run, references: references) }
                return try await AssistantEnvironment.runCommand(name, arguments: argv, timeout: timeout,
                                                                 input: input, progress: progress)
            }
            guard fields["ref"] == nil else { throw WorkspaceError.invalid(L10n.text("处理文本请使用 run_command。")) }
            return try await pool.start(name: name, arguments: argv, timeout: timeout, progress: progress)
        }
    }
}

extension BotPlanStep {
    static func parse(_ value: String) throws -> [BotPlanStep] {
        let rows = value.split(separator: "\n")
        guard (1...16).contains(rows.count) else { throw WorkspaceError.invalid(L10n.text("计划需要 1 到 16 步。")) }
        return try rows.map { row in
            let parts = row.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let state = State(rawValue: String(parts[0])), parts[1].count <= 120 else {
                throw WorkspaceError.invalid(L10n.text("计划每行需要状态和步骤描述。"))
            }
            return BotPlanStep(String(parts[1]), state: state)
        }
    }
}
