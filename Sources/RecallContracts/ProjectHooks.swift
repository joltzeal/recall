import Foundation

package enum ProjectHookClient: String, CaseIterable, Sendable {
    case codex, antigravity

    package var name: String { self == .codex ? "Codex" : "Antigravity" }
    package var directory: String { self == .codex ? ".codex" : ".agents" }
    package var events: [String] {
        let shared = ["SessionStart", "PostToolUse", "Stop"]
        return self == .codex ? shared + ["Interrupt", "PermissionRequest"] : shared
    }

    package var editTools: [String] { self == .codex ? ["apply_patch"] : ["write_file", "edit_file"] }
}

package enum ProjectHookState: Sendable {
    case absent, installed, outdated, legacy
}

package protocol ProjectHookConfiguring: Sendable {
    func state(_ client: ProjectHookClient, at root: String, project: UUID) async throws -> ProjectHookState
    func set(_ client: ProjectHookClient, at root: String, project: UUID, enabled: Bool) async throws
}

package extension URL {
    var quotedExecutable: String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

package extension WorkspaceRecord {
    func toolInstructions(actor: String = "工具名", executable: URL? = Bundle.main.executableURL) -> String {
        let binary = executable?.quotedExecutable ?? "Recall"
        return """
            在当前项目目录中运行 \(binary) --project-context，读取项目和任务的 JSON 快照。
            工作完成后，将一条 JSON 对象通过标准输入传给 \(binary) --project-update。
            核对当前目录返回的项目 id 为 \(id.key.uuidString)。若不一致请停止回写并提示我检查工作目录。
            使用最新快照里的项目 id 和 revision。示例中的占位值需替换为真实数据，只提交实际发生的更新。
            {"id":"\(id.key.uuidString)","revision":\(revision),"actor":"\(actor)","last":"本次完成的工作","next":"下一步","tasks":[{"id":"任务 UUID","revision":1,"stage":"已完成"}]}
            项目状态 projectStage 可选准备中、进行中、暂停中、已完成。任务 stage 可选待办、进行中、待检查、已完成。
            更新已有任务需使用任务自身的 id 和 revision。新任务传 title 和 stage。进行中和待检查可传 0 至 99 的整数 progress。可选 properties 为属性名和值的字符串字典。
            版本冲突时重新读取并核对，保留用户修改。
            """
    }
}
