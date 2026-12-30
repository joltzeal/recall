import Foundation
import GRDB
import RecallContracts

/// Source adapters open only local, read-only indexes. Recall's own records go through Workspace.
package actor LocalConversations: ConversationReading {
    let home: URL
    var dshCache = [URL: DSHEntry]()
    private var databaseCache = [URL: (Int, DatabaseQueue)]()

    package init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    package func snapshot(sources: Set<ConversationApp>, since: Date) async throws -> ConversationSnapshot {
        var result = ConversationSnapshot(items: [])
        for app in ConversationApp.allCases where sources.contains(app) {
            try Task.checkCancellation()
            do {
                let rows = switch app {
                case .codex: try codex(since)
                case .antigravity: try antigravity(since)
                case .dsh: try dsh(since)
                case .cursor: try cursor(since)
                }
                result.items += rows
            } catch {
                try Task.checkCancellation()
                result.unavailable.append(app)
            }
        }
        return result
    }

    private func database(_ relative: String, cache: Bool = true) throws -> DatabaseQueue? {
        let file = home.appending(path: relative)
        guard FileManager.default.fileExists(atPath: file.path) else {
            databaseCache[file] = nil
            return nil
        }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileIdentifierKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw WorkspaceError.unavailable }
        let number = Int(truncatingIfNeeded: info.fileIdentifier ?? 0)
        if let existing = databaseCache[file], existing.0 == number { return existing.1 }
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(0.15)
        let queue = try DatabaseQueue(path: file.path, configuration: config)
        if cache { databaseCache[file] = (number, queue) }
        return queue
    }

    private func codex(_ since: Date) throws -> [AgentConversation] {
        guard let state = try database(".codex/state_5.sqlite") else { return [] }
        let history = try database(".codex/thread_history_1.sqlite")
        let threads = try state.read { db in
            let named = try db.columns(in: "threads").contains { $0.name == "name" }
            let title = named ? "coalesce(nullif(name,''),title)" : "title"
            return try Row.fetchAll(db, sql: """
                SELECT id, substr(\(title),1,160) AS label, cwd, updated_at, rollout_path
                FROM threads WHERE archived = 0 AND updated_at >= ? AND source NOT LIKE ?
                ORDER BY updated_at DESC
                """, arguments: [Int(since.timeIntervalSince1970), "%subagent%"])
        }
        func collect(_ db: Database?) throws -> [AgentConversation] {
            try threads.compactMap { row -> AgentConversation? in
                try Task.checkCancellation()
                let raw: String = try row.decode(forColumn: "id")
                guard let key = UUID(uuidString: raw) else { return nil }
                let title: String? = try row.decode(forColumn: "label")
                let directory: String? = try row.decode(forColumn: "cwd")
                let updated = Date(timeIntervalSince1970: try row.decode(forColumn: "updated_at"))
                if let db, let turn = try Row.fetchOne(db, sql: """
                    SELECT turn_id, status, started_at, completed_at FROM thread_turns
                    WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1
                    """, arguments: [raw]) {
                    let phase: AgentConversation.Phase
                    switch try turn.decode(String.self, forColumn: "status") {
                    case "inProgress", "running": phase = .running
                    case "waitingForApproval", "needsApproval": phase = .approval
                    case "completed": phase = .completed
                    case "failed", "interrupted", "cancelled": phase = .interrupted
                    default: return nil
                    }
                    let ended: Double? = try turn.decode(forColumn: "completed_at")
                    let start: Double? = try turn.decode(forColumn: "started_at")
                    let turnID: String = try turn.decode(forColumn: "turn_id") ?? raw
                    let progress: Double? = phase == .running ? try? Double.fetchOne(db, sql: """
                        SELECT max(started_at_ms) / 1000.0 FROM thread_items WHERE thread_id = ? AND turn_id = ?
                        """, arguments: [raw, turnID]) : nil
                    return AgentConversation(app: .codex, key: key, title: title, directory: directory,
                                             phase: phase, turn: turnID,
                                             updated: (ended ?? progress ?? start).map(Date.init(timeIntervalSince1970:)) ?? updated,
                                             started: start.map(Date.init(timeIntervalSince1970:)))
                }
                guard let path: String = try row.decode(forColumn: "rollout_path") else { return nil }
                let root = home.appending(path: ".codex/sessions").resolvingSymlinksInPath()
                let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                guard file.path.hasPrefix(root.path + "/"), file.pathExtension == "jsonl",
                      file.lastPathComponent.contains(raw) else { return nil }
                return try? Self.rollout(file, key: key, title: title, directory: directory, updated: updated)
            }
        }
        if let history { return try history.read { try collect($0) } }
        return try collect(nil)
    }

    // Older desktop versions keep turn boundaries in the rollout only. Skip tool bodies.
    static func rollout(_ file: URL, key: UUID, title: String?, directory: String?, updated: Date) throws -> AgentConversation? {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        let end = try reader.seekToEnd()
        try reader.seek(toOffset: end - min(end, 1_048_576))
        guard let tail = try reader.read(upToCount: 1_048_576) else { return nil }
        for line in tail.split(separator: 10).reversed() {
            guard line.prefix(192).range(of: Data("event_msg".utf8)) != nil,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let event = object["payload"] as? [String: Any] else { continue }
            let phase: AgentConversation.Phase
            switch event["type"] as? String {
            case "task_started", "turn_started": phase = .running
            case "task_complete", "turn_complete": phase = .completed
            case "turn_aborted", "task_failed": phase = .interrupted
            case "exec_approval_request", "apply_patch_approval_request", "request_permissions": phase = .approval
            default: continue
            }
            return AgentConversation(app: .codex, key: key, title: title, directory: directory,
                                     phase: phase, turn: event["turn_id"] as? String ?? String(updated.timeIntervalSince1970),
                                     updated: updated)
        }
        return nil
    }

    private func antigravity(_ since: Date) throws -> [AgentConversation] {
        let folder = ".gemini/antigravity/"
        guard let summaries = try database(folder + "conversation_summaries.db") else { return [] }
        let rows = try summaries.read { db in
            try Row.fetchAll(db, sql: """
                SELECT conversation_id, title, workspace_uris, status, not_fully_idle, killed,
                       last_user_input_time, last_modified_time FROM conversation_summaries
                WHERE coalesce(parent_conversation_id,'') = '' AND last_modified_time >= ?
                ORDER BY last_modified_time DESC
                """, arguments: [String(since.ISO8601Format().prefix(10))])
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ value: String?) -> Date? {
            guard let stamp = value?.replacingOccurrences(of: " ", with: "T") else { return nil }
            return parser.date(from: stamp) ?? (try? Date(stamp, strategy: .iso8601))
        }
        return try rows.compactMap { row in
            let raw: String = try row.decode(forColumn: "conversation_id")
            guard let key = UUID(uuidString: raw), let updated = date(try row.decode(forColumn: "last_modified_time")),
                  updated >= since else { return nil }
            let input: String? = try row.decode(forColumn: "last_user_input_time")
            let started = date(input)
            let workspaces: String = try row.decode(forColumn: "workspace_uris") ?? "[]"
            let roots = try? JSONDecoder().decode([String].self, from: Data(workspaces.utf8))
            let url = roots?.count == 1 ? roots?.first.flatMap(URL.init(string:)) : nil
            let phase: AgentConversation.Phase
            let status: String = try row.decode(forColumn: "status") ?? ""
            let busy = try row.decode(Bool?.self, forColumn: "not_fully_idle") == true
            var token = input ?? String(updated.timeIntervalSince1970)
            if try row.decode(Bool?.self, forColumn: "killed") == true {
                phase = .interrupted
            } else if status == "CASCADE_RUN_STATUS_IDLE" && !busy {
                phase = .completed
            } else if status.contains("WAITING_FOR_USER") {
                phase = .approval
            } else if status.contains("RUNNING") || status.contains("BUSY") || busy {
                let steps = try database(folder + "conversations/" + raw + ".db", cache: false)
                let waiting = try steps?.read { db in
                    try Int.fetchOne(db, sql: """
                        SELECT idx FROM (SELECT idx, status FROM steps ORDER BY idx DESC LIMIT 32)
                        WHERE status = ? ORDER BY idx DESC LIMIT 1
                        """, arguments: [9])
                }
                if let waiting { phase = .approval; token += ":\(waiting)" }
                else { phase = .running }
            } else { return nil }
            return AgentConversation(app: .antigravity, key: key, title: try row.decode(forColumn: "title"),
                                     directory: url?.isFileURL == true ? url?.path : nil,
                                     phase: phase, turn: token, updated: updated, started: started)
        }
    }

    private func cursor(_ since: Date) throws -> [AgentConversation] {
        let root = "Library/Application Support/Cursor/User/"
        var items = [AgentConversation]()
        if let queue = try database(root + "globalStorage/state.vscdb") {
            items = try Self.composers(queue, key: "composer.composerHeaders", since: since, path: nil)
        }
        let manager = FileManager.default
        let storage = root + "workspaceStorage/"
        let directory = home.appending(path: storage)
        guard manager.fileExists(atPath: directory.path) else { return items }
        for folder in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            try Task.checkCancellation()
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink == false,
                  let queue = try database(storage + folder.lastPathComponent + "/state.vscdb", cache: false) else { continue }
            struct WorkspaceFolder: Decodable { let folder: URL }
            let metadata = folder.appending(path: "workspace.json")
            let url = try? JSONDecoder().decode(WorkspaceFolder.self, from: Data(contentsOf: metadata)).folder
            items += try Self.composers(queue, key: "composer.composerData", since: since,
                                        path: url?.isFileURL == true ? url?.path : nil)
        }
        return items
    }

    private static func composers(_ queue: DatabaseQueue, key: String, since: Date, path: String?) throws -> [AgentConversation] {
        return try queue.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT CAST(value AS BLOB) FROM ItemTable WHERE key = ?",
                                                arguments: [key]),
                  let headers = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = headers["allComposers"] as? [[String: Any]] else { return [] }
            return list.compactMap { item in
                guard item["isArchived"] as? Bool != true,
                      let raw = item["composerId"] as? String, let key = UUID(uuidString: raw),
                      let millis = item["lastUpdatedAt"] as? Double ?? item["createdAt"] as? Double else { return nil }
                let updated = Date(timeIntervalSince1970: millis / 1000)
                guard updated >= since else { return nil }
                let phase: AgentConversation.Phase
                switch item["status"] as? String {
                case "running", "generating": phase = .running
                case "waitingForApproval", "pendingApproval": phase = .approval
                case "completed", "finished": phase = .completed
                case "aborted", "failed": phase = .interrupted
                default: return nil
                }
                return AgentConversation(app: .cursor, key: key, title: item["name"] as? String,
                                         directory: path, phase: phase, turn: item["turnId"] as? String ?? String(millis),
                                         updated: updated)
            }
        }
    }
}
