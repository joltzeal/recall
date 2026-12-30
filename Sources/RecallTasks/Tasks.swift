import Foundation
import GRDB
import RecallContracts
import RecallPlatform

public enum Tasks {
    private static let board = Migration("tasks.004") { db in
        try db.execute(sql: """
            CREATE TABLE tasks_delegations (
                task TEXT PRIMARY KEY REFERENCES tasks(id), revision INTEGER NOT NULL, token TEXT NOT NULL UNIQUE
            );
            CREATE TRIGGER tasks_revoke AFTER UPDATE OF revision ON tasks BEGIN
                DELETE FROM tasks_delegations WHERE task = new.id;
            END;
            CREATE TABLE tasks_events (
                task TEXT NOT NULL REFERENCES tasks(id), revision INTEGER NOT NULL, project TEXT NOT NULL,
                stage TEXT NOT NULL, recorded REAL NOT NULL, actor TEXT,
                PRIMARY KEY (task, revision)
            );
            CREATE INDEX tasks_events_recent ON tasks_events(project, recorded DESC);
            CREATE TRIGGER tasks_board_created AFTER INSERT ON tasks
            WHEN json_extract(CAST(new.payload AS TEXT), '$.projectID') IS NOT NULL BEGIN
                INSERT INTO tasks_events(task, revision, project, stage, recorded)
                VALUES(new.id, new.revision, json_extract(CAST(new.payload AS TEXT), '$.projectID'),
                       json_extract(CAST(new.payload AS TEXT), '$.stage'), new.updated);
            END;
            CREATE TRIGGER tasks_board_changed AFTER UPDATE OF payload ON tasks
            WHEN json_extract(CAST(new.payload AS TEXT), '$.projectID') IS NOT NULL AND (
                json_extract(CAST(new.payload AS TEXT), '$.stage') IS NOT json_extract(CAST(old.payload AS TEXT), '$.stage')
                OR json_extract(CAST(new.payload AS TEXT), '$.projectID') IS NOT json_extract(CAST(old.payload AS TEXT), '$.projectID')
            ) BEGIN
                INSERT INTO tasks_events(task, revision, project, stage, recorded, actor)
                VALUES(new.id, new.revision, json_extract(CAST(new.payload AS TEXT), '$.projectID'),
                       json_extract(CAST(new.payload AS TEXT), '$.stage'), new.updated,
                       json_extract(CAST(new.payload AS TEXT), '$.completedBy'));
            END;
            """)
    }

    public static let module = Module(id: "tasks", migrations: CollectionName.tasks.migrations + [board]) { services in
        let store = DocumentStore(.tasks, storage: services.storage) { fields in
            let title = (fields["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw WorkspaceError.invalid(L10n.text("请填写任务。")) }
            let day = fields["day"] ?? ""
            guard day.isEmpty || LocalDay.date(day) != nil else {
                throw WorkspaceError.invalid(L10n.text("计划日期无效。"))
            }
            if let start = fields["startDay"], !start.isEmpty {
                guard LocalDay.date(start) != nil, start <= day else {
                    throw WorkspaceError.invalid(L10n.text("请填写有效的开始日期，结束日期须在开始当天或之后。"))
                }
            }
            let fallback: Stage = fields["done"] == "1" ? .completed : .waiting
            guard let stage = Stage(rawValue: fields["stage"] ?? fallback.rawValue) else {
                throw WorkspaceError.invalid(L10n.text("任务状态无效。"))
            }
            if stage == .active || stage == .review {
                let input = (fields["progress"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if input.isEmpty {
                    fields["progress"] = nil
                } else {
                    guard let percent = Int(input), (0...99).contains(percent) else {
                        throw WorkspaceError.invalid(L10n.text("进度请填 0 到 99 的整数，完成后请将状态改为「已完成」。"))
                    }
                    fields["progress"] = String(percent)
                }
            } else {
                fields["progress"] = nil
            }
            try BoardOrder.validate(fields["boardOrder"])
            if stage != .completed { fields["completedBy"] = nil }
            fields["title"] = title
            fields["stage"] = stage.rawValue
            fields["done"] = stage == .completed ? "1" : "0"
            return (title, [day, stage.rawValue].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        return Feature(id: "tasks", title: L10n.text("待办"), symbol: .task, fields: [
            Field("title", L10n.text("待办内容"), required: true, placeholder: L10n.text("准备做什么？")),
            Field("stage", L10n.text("状态"), kind: .stage),
            Field("startDay", L10n.text("开始日期"), kind: .day),
            Field("day", L10n.text("计划日期"), kind: .day),
            Field("progress", L10n.text("进度"), kind: .progress),
            Field("projectID", L10n.text("关联项目"), kind: .project)
        ], reader: TaskList(store: store, storage: services.storage), writer: store, layout: .tasks, writing: .summary(["title"]),
           badgeCount: { try await store.count() })
    }

    public static let plan = Module(id: "plan", dependencies: ["tasks"]) { services in
        let reader = try Aggregate(services, sources: ["tasks"]) { rows in
            rows.filter { $0.stage != .completed }
        }
        return Feature(id: "plan", title: L10n.text("计划"), symbol: .calendar,
                       reader: reader, searchable: false, layout: .plan)
    }
}

private struct TaskList: InboxCounting, RecordBatchReading, BoardEventReading, TaskHandoff, ConversationTaskWriting {
    let store: DocumentStore
    let storage: Storage

    private struct ExistingTask: Error { let key: UUID }

    func addConversationTask(_ draft: Draft) async throws -> (record: WorkspaceRecord, created: Bool) {
        guard let app = draft.values["conversationApp"], let key = draft.values["conversationID"] else {
            throw WorkspaceError.unavailable
        }
        do {
            let saved = try await store.save(draft, beforeWrite: { db in
                let match = try String.fetchOne(db, sql: """
                    SELECT id FROM tasks WHERE deletedAt IS NULL
                    AND json_extract(CAST(payload AS TEXT), '$.conversationApp') = ?
                    AND json_extract(CAST(payload AS TEXT), '$.conversationID') = ? LIMIT 1
                    """, arguments: [app, key])
                if let match, let id = UUID(uuidString: match) { throw ExistingTask(key: id) }
            }, inTransaction: { _, _ in })
            return (saved, true)
        } catch let existing as ExistingTask {
            guard let record = try await store.records(keys: [existing.key]).first else { throw WorkspaceError.conflict }
            return (record, false)
        }
    }

    func events(for project: UUID, limit: Int) async throws -> [BoardEvent] {
        try await storage.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.recorded, e.stage, e.actor, t.title
                FROM tasks_events e JOIN tasks t ON t.id = e.task
                WHERE e.project = ? AND t.deletedAt IS NULL
                    AND json_extract(CAST(t.payload AS TEXT), '$.projectID') = e.project
                ORDER BY e.recorded DESC, e.revision DESC, e.task LIMIT ?
                """, arguments: [project.uuidString, max(0, limit)]).map { row in
                let actor: String? = row["actor"]
                let label = (actor.map { $0 + " · " } ?? "") + (row["stage"] as String)
                return BoardEvent(date: Date(timeIntervalSince1970: row["recorded"]),
                                  text: label + "　" + (row["title"] as String))
            }
        }
    }

    func authorizeCompletion(of task: WorkspaceRecord) async throws -> URL {
        guard task.id.feature == CollectionName.tasks.id, task.stage != .completed else { throw WorkspaceError.unavailable }
        let token = UUID().uuidString
        guard let link = URL(string: "recall-task://complete/" + token) else { throw WorkspaceError.unavailable }
        try await storage.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO tasks_delegations(task, revision, token)
                SELECT id, revision, ? FROM tasks WHERE id = ? AND revision = ? AND deletedAt IS NULL
                """, arguments: [token, task.id.key.uuidString, task.revision])
            guard db.changesCount == 1 else { throw WorkspaceError.conflict }
        }
        return link
    }

    func revokeCompletion(of task: WorkspaceRecord) async throws {
        guard task.id.feature == CollectionName.tasks.id else { throw WorkspaceError.unavailable }
        try await storage.write { db in
            try db.execute(sql: "DELETE FROM tasks_delegations WHERE task = ? AND revision = ?",
                           arguments: [task.id.key.uuidString, task.revision])
        }
    }

    func complete(using url: URL) async throws -> WorkspaceRecord {
        guard let token = UUID(uuidString: url.lastPathComponent)?.uuidString,
              url.absoluteString == "recall-task://complete/" + token else { throw WorkspaceError.unavailable }
        let delegation = try await storage.read { db -> (UUID, Int) in
            guard let row = try Row.fetchOne(db, sql: "SELECT task, revision FROM tasks_delegations WHERE token = ?",
                                             arguments: [token]), let key = UUID(uuidString: row["task"]) else {
                throw WorkspaceError.conflict
            }
            return (key, row["revision"])
        }
        guard let task = try await store.records(keys: [delegation.0]).first,
              task.revision == delegation.1, task.stage != .completed else { throw WorkspaceError.conflict }
        var draft = task.changingStage(to: .completed)
        draft.values["completedBy"] = "Agent"
        // A revoke or replacement can race the initial lookup. Verify the grant under the write lock.
        return try await store.save(draft, beforeWrite: { db in
            guard try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM tasks_delegations WHERE task = ? AND revision = ? AND token = ?)
                """, arguments: [delegation.0.uuidString, delegation.1, token]) == true else { throw WorkspaceError.conflict }
        }, inTransaction: { _, _ in })
    }

    func records(keys: Set<UUID>) async throws -> [WorkspaceRecord] { try await store.records(keys: keys) }

    func inboxCount() async throws -> Int {
        try await store.inboxCount()
    }

    func list(query: String) async throws -> [WorkspaceRecord] {
        try await store.list(query: query).sorted(by: Self.ordered)
    }

    /// Open work first, dated work before unscheduled work, then chronological
    /// days. Equal days use the most recently updated record first and the
    /// record ID as a total tie-breaker so every enumeration is identical.
    private static func ordered(_ lhs: WorkspaceRecord, _ rhs: WorkspaceRecord) -> Bool {
        let lhsDone = lhs.stage == .completed
        if lhsDone != (rhs.stage == .completed) { return !lhsDone }
        if lhs.day.isEmpty != rhs.day.isEmpty { return !lhs.day.isEmpty }
        if lhs.day != rhs.day { return lhs.day < rhs.day }
        let lhsUpdated = lhs.updated ?? .distantPast
        let rhsUpdated = rhs.updated ?? .distantPast
        if lhsUpdated != rhsUpdated { return lhsUpdated > rhsUpdated }
        return lhs.id.key.uuidString < rhs.id.key.uuidString
    }
}
