import Foundation

public enum BotMode: String, Codable, CaseIterable, Sendable {
    case chat = "仅对话"
    case investigate = "只读调查"
    case assist = "协助执行"
    case create = "授权新建"

    package var allowsProposals: Bool { self == .assist || self == .create }
}

public enum BotFileOperation: String, Codable, CaseIterable, Sendable {
    case read = "read_file"
    case search = "search_content"
    case compare = "compare_files"
    case write = "write_file"
    case edit = "edit_file"
    case move = "move_file"
    case copy = "copy_file"
    case directory = "create_directory"

    package var title: String {
        switch self {
        case .read: L10n.text("读取文件")
        case .search: L10n.text("搜索正文")
        case .compare: L10n.text("比较文件")
        case .write: L10n.text("新建文件")
        case .edit: L10n.text("修改文件")
        case .move: L10n.text("移动文件")
        case .copy: L10n.text("复制文件")
        case .directory: L10n.text("新建文件夹")
        }
    }

    package var creates: Bool { self == .directory || self == .write }

    package var writes: Bool {
        switch self {
        case .read, .search, .compare: false
        default: true
        }
    }
}

public enum BotProcessOperation: String, Codable, CaseIterable, Sendable {
    case run = "run_command"
    case start = "start_process"
    case output = "read_output"
    case stop = "stop_process"
    case environment = "inspect_environment"

    package var title: String {
        switch self {
        case .run: L10n.text("执行命令")
        case .start: L10n.text("启动进程")
        case .output: L10n.text("读取输出")
        case .stop: L10n.text("停止进程")
        case .environment: L10n.text("检查命令环境")
        }
    }
}

public struct BotPlanStep: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case pending, running, done, skipped }
    package let text: String
    package let state: State

    package init(_ text: String, state: State) {
        self.text = text
        self.state = state
    }
}

/// Bound locally to the directory identity and exact preview the user reviewed.
package struct BotFileChange: Codable, Equatable, Sendable {
    package let target: URL
    package let parentIdentity: String
    package let parentProposal: UUID?
    package let original: String?
    package let updated: String?

    package init(target: URL, parentIdentity: String, parentProposal: UUID?, original: String?, updated: String?) {
        self.target = target
        self.parentIdentity = parentIdentity
        self.parentProposal = parentProposal
        self.original = original
        self.updated = updated
    }
}

extension BotRun {
    package var latestPlan: [BotPlanStep] {
        for item in toolCards.reversed() where item.state == .completed {
            if case .plan(let steps) = item.action { return steps }
        }
        return []
    }

    package var interruption: String? {
        guard !active, !automatic, !remote, !advisory, executionMode != .chat,
              !toolCards.contains(where: { $0.state == .pending }) else { return nil }
        if let pauseReason { return pauseReason }
        // Early builds marked unfinished plans as successful when the model stopped calling tools.
        guard status == .done, latestPlan.contains(where: { $0.state == .running || $0.state == .pending }),
              !toolCards.contains(where: { $0.isFileChange || $0.record != nil || $0.state == .declined }) else { return nil }
        return L10n.text("上次执行结束时，计划中还有未完成的步骤。")
    }

    package var executionMode: BotMode {
        if remote || automatic || advisory || messageOnly == true { return .chat }
        return mode ?? .assist
    }

    package var sharesNames: Bool { localFolder != nil && shareNames == true && executionMode != .chat }
    package var sharesText: Bool { localFolder != nil && shareText == true && executionMode != .chat }
}

extension BotTool {
    package var isFileChange: Bool {
        switch action {
        case .trash: true
        case .file(let operation, _): operation.writes
        default: false
        }
    }
}

public struct BotActivity: Sendable {
    package var steps: [BotPlanStep] = []
    package var recent: [String] = []
    package var current = ""
    package var output = ""

    package init() {}
}
