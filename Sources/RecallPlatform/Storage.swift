import Foundation
import GRDB
import RecallContracts

public struct Migration: Sendable {
    let name: String
    let apply: @Sendable (Database) throws -> Void

    public init(_ name: String, apply: @escaping @Sendable (Database) throws -> Void) {
        self.name = name
        self.apply = apply
    }
}

public struct Storage: Sendable {
    let collections: Set<FeatureID>
    package let appliedMigrations: Set<String>
    package let index = KnowledgeIndex()
    private let queue: DatabaseQueue

    public static func defaultURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appending(path: "Recall/workspace.sqlite")
    }

    public init(file: URL?, migrations: [Migration]) throws {
        let migrations = migrations + [KnowledgeIndex.migration, LocalSessions.migration, LocalSessions.searchMigration,
            Migration("knowledge.002") { db in
                try db.execute(sql: "DELETE FROM knowledge_ready WHERE feature = ?", arguments: [CollectionName.bookmarks.rawValue])
            }, Self.assistantMigration, LocalVault.migration, LocalVault.biometricMigration,
            VaultInbox.migration, Self.sitesMigration]
        var names = Set<String>()
        for item in migrations {
            guard !item.name.isEmpty, names.insert(item.name).inserted else {
                throw WorkspaceError.invalidRegistration(item.name)
            }
        }
        appliedMigrations = names
        collections = Set(names.compactMap { name in
            guard name.hasSuffix(".001") else { return nil }
            return CollectionName(rawValue: String(name.dropLast(4)))?.id
        })
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(5)
        if let file {
            guard file.isFileURL else { throw WorkspaceError.invalid(L10n.text("请选择本地数据库路径。")) }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            queue = try DatabaseQueue(path: file.path, configuration: config)
        } else {
            queue = try DatabaseQueue(configuration: config)
        }

        // A single lock covers both version checks and DDL for simultaneous launches.
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS recall_schema (
                    name TEXT PRIMARY KEY NOT NULL, applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
                )
                """)
            let existing = Set(try String.fetchAll(db, sql: "SELECT name FROM recall_schema"))
            if let unknown = existing.subtracting(names).sorted().first {
                throw WorkspaceError.invalid(L10n.text("数据库包含当前版本无法识别的迁移 %@，请使用匹配的版本。", "\(unknown)"))
            }
            for item in migrations where !existing.contains(item.name) {
                try item.apply(db)
                try db.execute(sql: "INSERT INTO recall_schema(name) VALUES (?)", arguments: [item.name])
            }
        }
    }

    public func read<T: Sendable>(_ operation: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await queue.read(operation)
    }

    public func write<T: Sendable>(_ operation: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await queue.write(operation)
    }
}
