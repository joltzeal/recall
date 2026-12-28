import Foundation
import GRDB
import RecallContracts
import RecallPlatform

extension Projects {
    static let deliveries = Migration("projects.008") { db in
        try db.execute(sql: """
            ALTER TABLE projects ADD COLUMN reportStatus TEXT;
            ALTER TABLE projects_events ADD COLUMN delivery TEXT;
            CREATE INDEX projects_delivery ON projects_events(project, delivery, recorded)
                WHERE delivery IS NOT NULL;
            """)
    }

    static let profiles = Migration("projects.007") { db in
        try db.execute(sql: """
            ALTER TABLE projects ADD COLUMN profile TEXT NOT NULL DEFAULT '{}';
            ALTER TABLE projects ADD COLUMN profileText TEXT NOT NULL DEFAULT '';
            ALTER TABLE projects ADD COLUMN createdAt REAL;
            ALTER TABLE projects ADD COLUMN reporter TEXT;
            ALTER TABLE projects ADD COLUMN reportedAt REAL;
            ALTER TABLE projects_events ADD COLUMN detail TEXT;
            DROP TRIGGER projects_created;
            DROP TRIGGER projects_changed;
            DROP TRIGGER projects_deleted;
            DROP TABLE projects_search;
            CREATE VIRTUAL TABLE projects_search USING fts5(
                id UNINDEXED, name, path, document, tool, last, next, goal, profileText
            );
            INSERT INTO projects_search SELECT id, name, path, document, tool, last, next, goal, profileText
                FROM projects WHERE deletedAt IS NULL;
            CREATE TRIGGER projects_created AFTER INSERT ON projects BEGIN
                INSERT INTO projects_search SELECT new.id, new.name, new.path, new.document, new.tool,
                    new.last, new.next, new.goal, new.profileText WHERE new.deletedAt IS NULL;
            END;
            CREATE TRIGGER projects_changed AFTER UPDATE ON projects BEGIN
                DELETE FROM projects_search WHERE id = old.id;
                INSERT INTO projects_search SELECT new.id, new.name, new.path, new.document, new.tool,
                    new.last, new.next, new.goal, new.profileText WHERE new.deletedAt IS NULL;
            END;
            CREATE TRIGGER projects_deleted AFTER DELETE ON projects BEGIN
                DELETE FROM projects_search WHERE id = old.id;
            END;
            """)
    }

    static func profile(_ row: Row) throws -> Values {
        guard let text: String = row["profile"], text != "{}" else { return [:] }
        return try JSONDecoder().decode(Values.self, from: Data(text.utf8)).validatedProfile()
    }

    static func checkRoots(_ db: Database, _ id: UUID, _ values: Values) throws {
        let roots = try ProjectLocation.roots(values)
        guard !roots.isEmpty else { return }
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT path, profile FROM projects WHERE deletedAt IS NULL AND id <> ?
            """, arguments: [id.uuidString])
        while let row = try cursor.next() {
            var other = try profile(row)
            other["path"] = row["path"]
            guard roots.isDisjoint(with: other.projectRoots.compactMap(ProjectLocation.canonical)) else {
                throw WorkspaceError.invalid(L10n.text("此目录已有项目，请打开原项目或选择其他目录。"))
            }
        }
    }
}

// Composition supplies the task owner's writes, using the same transaction as the report.
package protocol ProjectReporting: RecordWriter {
    func report(_ draft: Draft, at path: String, actor: String, changes: [String], delivery: ProjectDelivery?,
                commit: @escaping @Sendable (Database) throws -> Void) async throws -> WorkspaceRecord
}

package struct ProjectDelivery: Sendable {
    let key: String
    let status: String
    let since: Double

    package init(key: String, status: String, since: Double = 0) {
        self.key = key
        self.status = status
        self.since = since
    }
}
