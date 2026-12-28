import Foundation
import GRDB
import RecallContracts
import RecallPlatform

public enum Projects {
    public static let id: FeatureID = "projects"
    public static let tools = Module(id: "agents", dependencies: [id], migrations: [ProjectAgents.migration]) { services in
        let reader = try Aggregate(services, sources: [id])
        return Feature(id: "agents", title: L10n.text("项目工具"), symbol: .terminal,
                       reader: reader, searchable: false, layout: .tools, agents: ProjectAgents(storage: services.storage))
    }

    private static let pins = Migration("projects.002") { db in
        try db.execute(sql: "ALTER TABLE projects ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0 CHECK(pinned IN (0,1))")
    }
    private static let trash = Migration("projects.005") { db in
        try StoredTrash.Table.projects.migrate(db)
        try db.execute(sql: """
            DROP TRIGGER projects_changed;
            CREATE TRIGGER projects_changed AFTER UPDATE ON projects BEGIN
                DELETE FROM projects_search WHERE id = old.id;
                INSERT INTO projects_search SELECT new.id, new.name, new.path, new.document, new.tool, new.last, new.next
                    WHERE new.deletedAt IS NULL;
            END;
            """)
    }

    private static let board = Migration("projects.006") { db in
        try db.execute(sql: """
            ALTER TABLE projects ADD COLUMN goal TEXT NOT NULL DEFAULT '';
            ALTER TABLE projects ADD COLUMN projectStage TEXT;
            ALTER TABLE projects ADD COLUMN boardOrder TEXT;
            UPDATE projects SET projectStage = CASE WHEN active = 1 THEN ? ELSE ? END;
            """, arguments: [ProjectStage.active.rawValue, ProjectStage.paused.rawValue])
        try db.execute(sql: """
            CREATE TABLE projects_events (
                project TEXT NOT NULL REFERENCES projects(id), revision INTEGER NOT NULL,
                recorded REAL NOT NULL, stage TEXT NOT NULL, PRIMARY KEY(project, revision)
            );
            """)
    }

    public static let module = Module(id: id, migrations: [schema, pins, documents, documentHistory, trash, board, profiles, deliveries]) { services in
        let repository = ProjectRepository(storage: services.storage)
        return Feature(id: id, title: L10n.text("项目"), symbol: .folder, fields: [
            Field("name", L10n.text("项目名称"), required: true, placeholder: L10n.text("输入项目名称")),
            Field("goal", L10n.text("目标"), kind: .multiline, placeholder: L10n.text("想达成什么？")),
            Field("path", L10n.text("本地目录"), kind: .directory(nameField: "name"), placeholder: L10n.text("选择文件夹或粘贴路径")),
            Field("projectKind", L10n.text("项目类型")),
            Field("summary", L10n.text("项目摘要"), kind: .multiline),
            Field("tags", L10n.text("项目标签"), kind: .tags),
            Field("aliases", L10n.text("别名")),
            Field("last", L10n.text("上次做到"), kind: .multiline, placeholder: L10n.text("记录当前进度…")),
            Field("next", L10n.text("下一步"), kind: .multiline, placeholder: L10n.text("下次从哪里继续？")),
            Field("projectStage", L10n.text("项目状态"), kind: .projectStage),
            Field("pinned", L10n.text("置顶项目"), kind: .toggle)
        ], reader: repository, writer: repository, layout: .projects, writing: .projectDocument, templates: [.projectProfile])
    }

    private static let schema = Migration("projects.001") { db in
        try db.execute(sql: """
            CREATE TABLE projects (
                id TEXT PRIMARY KEY NOT NULL,
                revision INTEGER NOT NULL CHECK(revision > 0),
                name TEXT NOT NULL, path TEXT NOT NULL, command TEXT NOT NULL,
                tool TEXT NOT NULL, last TEXT NOT NULL, next TEXT NOT NULL,
                active INTEGER NOT NULL CHECK(active IN (0,1)),
                updated REAL NOT NULL
            );
            CREATE INDEX projects_order ON projects(active DESC, updated DESC, id);
            CREATE TABLE projects_progress (
                project TEXT NOT NULL REFERENCES projects(id),
                revision INTEGER NOT NULL, last TEXT NOT NULL, next TEXT NOT NULL,
                recorded REAL NOT NULL,
                PRIMARY KEY(project, revision)
            );
            CREATE VIRTUAL TABLE projects_search USING fts5(
                id UNINDEXED, name, path, command, tool, last, next
            );
            CREATE TRIGGER projects_created AFTER INSERT ON projects BEGIN
                INSERT INTO projects_search VALUES (
                    new.id, new.name, new.path, new.command, new.tool, new.last, new.next
                );
            END;
            CREATE TRIGGER projects_changed AFTER UPDATE ON projects BEGIN
                DELETE FROM projects_search WHERE id = old.id;
                INSERT INTO projects_search VALUES (
                    new.id, new.name, new.path, new.command, new.tool, new.last, new.next
                );
            END;
            CREATE TRIGGER projects_deleted AFTER DELETE ON projects BEGIN
                DELETE FROM projects_search WHERE id = old.id;
            END;
            """)
    }
}

private struct ProjectRepository: ProjectDocumentReading, ProjectReporting, IndexedStore, RecordBatchReading, BoardEventReading {
    let storage: Storage
    var trash: (any RecordTrash)? {
        StoredTrash(.projects, storage: storage, decode: Self.record) { db, record in
            try Projects.checkRoots(db, record.id.key, record.values)
        }
    }

    private static func record(_ row: Row) throws -> WorkspaceRecord {
        guard let key = UUID(uuidString: row["id"]) else {
            throw WorkspaceError.invalid(L10n.text("项目标识损坏，无法加载。"))
        }
        let name: String = row["name"]
        let next: String = row["next"]
        let path: String = row["path"]
        let active: Bool = row["active"]
        let pinned: Bool = row["pinned"]
        var values: Values = [
            "name": name, "path": path, "document": row["document"],
            "tool": row["tool"], "last": row["last"], "next": next,
            "active": active ? "1" : "0", "pinned": pinned ? "1" : "0"
        ]
        values["projectStage"] = row["projectStage"] ?? (active ? ProjectStage.active : .paused).rawValue
        values["boardOrder"] = row["boardOrder"]
        if let goal: String = row["goal"], !goal.isEmpty { values["goal"] = goal }
        values.merge(try Projects.profile(row)) { existing, _ in existing }
        if let created: Double = row["createdAt"] { values["createdAt"] = String(created) }
        if let reported: Double = row["reportedAt"] {
            values["reportedAt"] = String(reported)
            values["reporter"] = row["reporter"]
            values["reportStatus"] = row["reportStatus"]
        }
        return WorkspaceRecord(id: RecordID(Projects.id, key: key), revision: row["revision"],
                               title: name, subtitle: next.isEmpty ? path : next, values: values,
                               updated: Date(timeIntervalSince1970: row["updated"]))
    }

    func enumerate(_ db: Database, visit: (WorkspaceRecord) throws -> Void) throws {
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM projects WHERE deletedAt IS NULL")
        while let row = try rows.next() { try visit(Self.record(row)) }
    }

    private static let listOrder = " ORDER BY active DESC, updated DESC, id"

    func records(keys: Set<UUID>) async throws -> [WorkspaceRecord] {
        guard !keys.isEmpty else { return [] }
        return try await storage.read { db in
            let slots = Array(repeating: "?", count: keys.count).joined(separator: ",")
            return try Row.fetchAll(db, sql: "SELECT * FROM projects WHERE deletedAt IS NULL AND id IN (\(slots))" + Self.listOrder,
                                    arguments: StatementArguments(keys.map(\.uuidString))).map(Self.record)
        }
    }

    func list(query: String) async throws -> [WorkspaceRecord] {
        try await storage.read { db in
            if query.isEmpty {
                return try Row.fetchAll(db, sql: "SELECT * FROM projects WHERE deletedAt IS NULL" + Self.listOrder).map(Self.record)
            }
            // Quoted FTS phrases support word searches. Literal matching covers CJK substrings and punctuation.
            let phrase = "\"" + query.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            let extra = storage.appliedMigrations.contains("projects.007") ? " || char(10) || profileText" : ""
            let sql = """
                SELECT * FROM projects WHERE deletedAt IS NULL AND (id IN (
                    SELECT id FROM projects_search WHERE projects_search MATCH ?
                ) OR instr(lower(name || char(10) || path || char(10) || document || char(10)
                    || tool || char(10) || last || char(10) || next || char(10) || goal\(extra)), lower(?)) > 0)
                """
            return try Row.fetchAll(db, sql: sql + Self.listOrder, arguments: [phrase, query]).map(Self.record)
        }
    }

    func history(for id: RecordID, limit: Int) async throws -> [ProgressEntry] {
        guard id.feature == Projects.id, limit > 0 else { throw WorkspaceError.unavailable }
        return try await storage.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT revision, recorded, last, next FROM projects_progress
                WHERE project = ? ORDER BY recorded DESC, revision DESC LIMIT ?
                """, arguments: [id.key.uuidString, limit])
            return rows.map { row in
                ProgressEntry(revision: row["revision"], recorded: Date(timeIntervalSince1970: row["recorded"]),
                              last: row["last"], next: row["next"])
            }
        }
    }

    func documents(for id: RecordID, before: Int, limit: Int) async throws -> [ProjectDocumentVersion] {
        guard id.feature == Projects.id, limit > 0 else { throw WorkspaceError.unavailable }
        return try await storage.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT revision, document, archived FROM projects_document_history
                WHERE project = ? AND revision < ? ORDER BY revision DESC LIMIT ?
                """, arguments: [id.key.uuidString, before, min(limit, 50)])
            return rows.map { row in
                ProjectDocumentVersion(project: id, revision: row["revision"], text: row["document"],
                                       archived: Date(timeIntervalSince1970: row["archived"]))
            }
        }
    }

    func events(for project: UUID, limit: Int) async throws -> [BoardEvent] {
        try await storage.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM projects_events WHERE project = ?
                ORDER BY revision DESC LIMIT ?
                """, arguments: [project.uuidString, max(0, limit)]).map { row in
                BoardEvent(date: Date(timeIntervalSince1970: row["recorded"]), text: row["detail"] ?? L10n.text("项目状态 · %@", L10n.text(row["stage"] as String)))
            }
        }
    }

    func save(_ draft: Draft) async throws -> WorkspaceRecord {
        try await write(draft, actor: nil, changes: [], commit: { _ in })
    }

    func report(_ draft: Draft, at path: String, actor: String, changes: [String], delivery: ProjectDelivery?,
                commit: @escaping @Sendable (Database) throws -> Void) async throws -> WorkspaceRecord {
        try await write(draft, actor: actor, changes: changes, delivery: delivery) { db in
            // A new, more specific project can claim this directory between lookup
            // and commit without changing the parent project's revision.
            var projects = [WorkspaceRecord]()
            try enumerate(db) { projects.append($0) }
            guard try ProjectLocation.match(path, in: projects)?.id == draft.id else { throw WorkspaceError.conflict }
            try commit(db)
        }
    }

    private func write(_ draft: Draft, actor: String?, changes: [String], delivery: ProjectDelivery? = nil,
                       commit: @escaping @Sendable (Database) throws -> Void) async throws -> WorkspaceRecord {
        let key = draft.id.key.uuidString
        let values = draft.values
        let name = (values["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft.id.feature == Projects.id, !name.isEmpty else {
            throw WorkspaceError.invalid(L10n.text("请填写项目名称。"))
        }
        let path = values["path"] ?? ""
        let profile = try values.validatedProfile()
        let supportsProfile = storage.appliedMigrations.contains("projects.007")
        guard supportsProfile || (profile.isEmpty && actor == nil) else { throw WorkspaceError.unavailable }
        let profileText = ([values.projectTopics] + values.additionalRoots
            + values.projectProperties.filter(\.localOnly).map { $0.name + " " + $0.value }).joined(separator: "\n")
        let document = values["document"] ?? values["command"] ?? ""
        let tool = values["tool"] ?? ""
        let last = values["last"] ?? ""
        let next = values["next"] ?? ""
        try BoardOrder.validate(values["boardOrder"])
        if let raw = values["projectStage"], ProjectStage(rawValue: raw) == nil {
            throw WorkspaceError.invalid(L10n.text("项目状态无效。"))
        }
        return try await storage.write { db in
            let old = try Row.fetchOne(db, sql: "SELECT * FROM projects WHERE id = ?", arguments: [key])
            let previous = try old.map(Self.record)
            let deletedAt: Double? = old?["deletedAt"]
            guard deletedAt == nil, previous?.revision == draft.expectedRevision else { throw WorkspaceError.conflict }
            if actor != nil, previous?.values["projectAccess"] != "1" { throw WorkspaceError.conflict }
            let supportsDelivery = storage.appliedMigrations.contains("projects.008")
            if let delivery, let previous {
                guard supportsDelivery else { throw WorkspaceError.unavailable }
                let duplicate = try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM projects_events WHERE project = ? AND delivery = ? AND recorded >= ?)
                    """, arguments: [key, delivery.key, delivery.since])
                if duplicate == true { return previous }
            }
            if supportsProfile && values.projectRoots != (previous?.values.projectRoots ?? []) {
                try Projects.checkRoots(db, draft.id.key, values)
            }
            let previousProfile = try old.map(Projects.profile) ?? [:]
            let profileChanged = profile != previousProfile
            let newProgress = last != (previous?.values["last"] ?? "") || next != (previous?.values["next"] ?? "")
            var stage = ProjectStage(values: values)
            // Older editors can still toggle the active flag on an existing snapshot.
            if let previous, stage == previous.projectStage, values["active"] != previous.values["active"] {
                stage = values["active"] == "1" ? .active : .paused
            }
            let stageChanged = stage != previous?.projectStage
            let goal = values["goal"] ?? ""
            let changed = actor != nil || profileChanged || stageChanged || newProgress || document != (previous?.values["document"] ?? "") ||
                goal != (previous?.values["goal"] ?? "")
            let date = changed ? Date() : previous?.updated ?? Date()
            let pinned = values["pinned"] == "1"
            let version = (previous?.revision ?? 0) + 1
            let supportsBoard = storage.appliedMigrations.contains("projects.006")
            var arguments: StatementArguments = [key, version, name, path, document, tool, last, next,
                                                  stage == .active, date.timeIntervalSince1970, pinned]
            if supportsBoard {
                arguments += [stage.rawValue, values["boardOrder"], goal]
            } else if stage == .planned || stage == .completed || values["boardOrder"] != nil || !goal.isEmpty {
                throw WorkspaceError.unavailable
            }
            if supportsProfile {
                let data = try JSONEncoder().encode(profile)
                let original: Double? = old?["createdAt"]
                let created = old == nil ? date.timeIntervalSince1970 : original
                let reporter: String? = actor ?? old?["reporter"]
                let reported: Double? = actor == nil ? old?["reportedAt"] : date.timeIntervalSince1970
                arguments += [String(decoding: data, as: UTF8.self), profileText, created, reporter, reported]
            }
            let updateStatus = supportsDelivery && actor != nil
            if updateStatus { arguments += [delivery?.status] }
            try db.execute(sql: """
                INSERT INTO projects(id, revision, name, path, document, tool, last, next, active, updated, pinned
                                     \(supportsBoard ? ", projectStage, boardOrder, goal" : "")
                                     \(supportsProfile ? ", profile, profileText, createdAt, reporter, reportedAt" : ""))
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? \(supportsBoard ? ", ?, ?, ?" : "") \(supportsProfile ? ", ?, ?, ?, ?, ?" : ""))
                ON CONFLICT(id) DO UPDATE SET
                    revision = excluded.revision, name = excluded.name, path = excluded.path,
                    document = excluded.document, tool = excluded.tool, last = excluded.last,
                    next = excluded.next, active = excluded.active, updated = excluded.updated, pinned = excluded.pinned
                    \(supportsBoard ? ", projectStage = excluded.projectStage, boardOrder = excluded.boardOrder, goal = excluded.goal" : "")
                    \(supportsProfile ? ", profile = excluded.profile, profileText = excluded.profileText, reporter = excluded.reporter, reportedAt = excluded.reportedAt" : "")
                    \(updateStatus ? ", reportStatus = ?" : "")
                """, arguments: arguments)
            if supportsProfile && (actor != nil || (profileChanged && previous != nil)) {
                var lines = changes
                if let delivery { lines.append(delivery.status) }
                if stageChanged { lines.insert(L10n.text("项目状态 · %@", L10n.text(stage.rawValue)), at: 0) }
                if profileChanged && actor == nil { lines.append(L10n.text("更新了项目属性")) }
                let detail = ([actor].compactMap { $0 } + lines).joined(separator: " · ")
                if supportsDelivery {
                    try db.execute(sql: """
                        INSERT INTO projects_events(project, revision, recorded, stage, detail, delivery)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """, arguments: [key, version, date.timeIntervalSince1970, stage.rawValue, detail, delivery?.key])
                } else {
                    try db.execute(sql: "INSERT INTO projects_events(project, revision, recorded, stage, detail) VALUES (?, ?, ?, ?, ?)",
                                   arguments: [key, version, date.timeIntervalSince1970, stage.rawValue, detail])
                }
            } else if supportsBoard && stageChanged {
                try db.execute(sql: "INSERT INTO projects_events(project, revision, recorded, stage) VALUES (?, ?, ?, ?)",
                               arguments: [key, version, date.timeIntervalSince1970, stage.rawValue])
            }
            if newProgress {
                try db.execute(sql: """
                    INSERT INTO projects_progress(project, revision, last, next, recorded)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [key, version, last, next, date.timeIntervalSince1970])
            }
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM projects WHERE id = ?", arguments: [key])
            else { throw WorkspaceError.conflict }
            let saved = try Self.record(row)
            try storage.index.update(db, saved)
            try commit(db)
            return saved
        }
    }
}
