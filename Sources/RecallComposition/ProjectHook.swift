import Foundation
import RecallContracts
import RecallProjects

/// Decode only routing and lifecycle metadata. In particular, neither the
/// transcript nor the user's request is needed to process a client callback.
struct ProjectHook: Decodable {
    struct ToolCall: Decodable { let name: String }
    let cwd: String
    let hook_event_name: String?
    let session_id: String?
    let turn_id: String?
    let tool_name: String?
    let hookEventName: String?
    let toolCall: ToolCall?
    let conversationId: String?
    let rootConversationId: String?
    let workspacePaths: [String]?
    let executionNum: Int?
    let fullyIdle: Bool?
    let terminationReason: String?

    private func delivery(for client: ProjectHookClient, event: String) -> ProjectDelivery? {
        let editing = event == "PostToolUse"
        let editStatus = "已调用文件编辑工具"
        if client == .codex {
            guard let session_id, let turn_id, !session_id.isEmpty, !turn_id.isEmpty,
                  session_id.utf8.count <= 128, turn_id.utf8.count <= 128 else { return nil }
            let key = "codex:\(session_id):\(turn_id)"
            if editing {
                guard let tool_name, client.editTools.contains(tool_name) else { return nil }
                return ProjectDelivery(key: "edit:" + key, status: editStatus)
            }
            return ProjectDelivery(key: key,
                                   status: event == "Interrupt" ? "本轮已中断" : "本轮已结束")
        }
        guard let conversationId, !conversationId.isEmpty, conversationId.utf8.count <= 128 else { return nil }
        if editing {
            guard let toolCall, client.editTools.contains(toolCall.name) else { return nil }
            return ProjectDelivery(key: "edit:antigravity:" + conversationId, status: editStatus,
                                   since: Date().timeIntervalSince1970 - 30)
        }
        guard fullyIdle != false else { return nil }
        let status = switch terminationReason {
        case "ERROR": "本轮运行出错"
        case "USER_CANCELED": "本轮已取消"
        case "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED": "本轮达到执行上限"
        default: "本轮已结束"
        }
        // Antigravity's executionNum restarts for a new prompt. Coalesce only
        // immediate duplicate deliveries, never all turns in a conversation.
        return ProjectDelivery(key: "antigravity:\(conversationId):\(executionNum ?? 0):\(status)",
                               status: status, since: Date().timeIntervalSince1970 - 2)
    }

    func receive(in workspace: Workspace, client: ProjectHookClient, projectID: UUID,
                 binary: URL, files: any ProjectHookConfiguring) async throws -> (output: Data, changed: Bool) {
        let event = client == .codex ? hook_event_name : hookEventName
        let idle = client == .antigravity && event == "Stop" ? #"{"decision":"allow"}"# : "{}"
        let ignored = (Data(idle.utf8), false)
        guard let event, client.events.contains(event), cwd.hasPrefix("/"),
              let directory = ProjectLocation.canonical(cwd),
              (try? URL(fileURLWithPath: directory).resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else { return ignored }
        if client == .antigravity, let rootConversationId, rootConversationId != conversationId { return ignored }
        for attempt in 0..<3 {
            guard let project = try await workspace.project(at: directory), project.id.key == projectID,
                  project.values["projectAccess"] == "1",
                  let writer = workspace[project.id.feature]?.writer as? any ProjectReporting else { return ignored }
            let roots = try ProjectLocation.roots(project.values)
            guard let root = roots.filter({ directory == $0 || directory.hasPrefix($0 == "/" ? "/" : $0 + "/") })
                    .max(by: { $0.count < $1.count }),
                  [.installed, .legacy].contains(try await files.state(client, at: root, project: projectID)) else { return ignored }
            if client == .antigravity, let paths = workspacePaths {
                // A single Antigravity conversation can span unrelated projects.
                for path in paths {
                    guard try await workspace.project(at: path)?.id == project.id else { return ignored }
                }
            }
            if event == "PermissionRequest" {
                if let session_id, let key = UUID(uuidString: session_id),
                   let turn_id, let turn = UUID(uuidString: turn_id) {
                    DistributedNotificationCenter.default().postNotificationName(
                        .recallApprovalRequested, object: key.uuidString,
                        userInfo: ["turn": turn.uuidString], deliverImmediately: true)
                }
                return ignored
            }
            if event == "SessionStart" {
                let guidance = """
                    用户已为此目录启用 Recall 项目回写。每轮实际变更项目时，在回复前按以下方式提交简短进展和能确认的看板变更。
                    仅处理与本轮工作直接相关的任务。保留人工内容，排除敏感信息。纯问答跳过。回写失败时告知用户。
                    \(project.toolInstructions(actor: client.name, executable: binary))
                    """
                let response: [String: Any]
                if client == .codex {
                    response = ["hookSpecificOutput": ["hookEventName": event, "additionalContext": guidance]]
                } else {
                    response = ["injectSteps": [["systemMessage": ["systemMessage": guidance]]]]
                }
                return (try JSONSerialization.data(withJSONObject: response), false)
            }
            guard let delivery = delivery(for: client, event: event) else { return ignored }
            do {
                let saved = try await writer.report(Draft(editing: project), at: directory, actor: client.name,
                                                    changes: [], delivery: delivery) { _ in }
                return (ignored.0, saved.revision != project.revision)
            } catch WorkspaceError.conflict where attempt < 2 {
                // Rebase only the lifecycle receipt. Structured user edits still
                // require their exact project and task revisions.
                continue
            }
        }
        throw WorkspaceError.conflict
    }
}
