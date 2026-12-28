import Foundation
import GRDB
import CryptoKit
import CommonCrypto
import RecallContracts

public struct LocalVault: CredentialVault {
    static let migration = Migration("vault.001") { db in
        try db.execute(sql: """
            CREATE TABLE vault_book (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                revision INTEGER NOT NULL,
                sealed BLOB NOT NULL
            )
            """)
    }

    static let biometricMigration = Migration("vault.002") { db in
        try db.execute(sql: """
            CREATE TABLE vault_credentials (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                revision INTEGER NOT NULL,
                sealed BLOB NOT NULL,
                biometric BLOB
            )
            """)
    }

    private let storage: Storage
    private let biometrics: any VaultBiometrics

    public var supportsTouchID: Bool { biometrics.available }

    init(storage: Storage, biometrics: any VaultBiometrics) {
        self.storage = storage
        self.biometrics = biometrics
    }

    public func touchIDEnabled() async throws -> Bool {
        try await storage.read { db in
            try Bool.fetchOne(db, sql: "SELECT biometric IS NOT NULL FROM vault_credentials") == true
        }
    }

    public init(storage: Storage) { self.init(storage: storage, biometrics: VaultTouchID()) }

    public func exists() async throws -> Bool {
        try await storage.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM vault_credentials)") == true
        }
    }

    public func capture(_ item: Credential) async throws {
        try await storage.write { db in
            try Task.checkCancellation()
            try VaultInbox.enqueue(item, in: db, limit: UnlockedVault.limit)
        }
    }

    public func create(pin: String, backup: Data?) async throws -> VaultSnapshot {
        let writer: UnlockedVault
        let items: [Credential]
        if let backup {
            (writer, items) = try open(backup, pin: pin)
        } else {
            writer = try UnlockedVault(storage: storage, biometrics: biometrics, pin: pin)
            items = []
        }
        return try await writer.receive(items, revision: 0)
    }

    public func unlock(pin: String) async throws -> VaultSnapshot {
        let (revision, sealed, _) = try await record()
        let (writer, items) = try open(sealed, pin: pin)
        return try await writer.receive(items, revision: revision)
    }

    public func unlockWithTouchID() async throws -> VaultSnapshot {
        let (revision, sealed, wrapped) = try await record()
        guard let wrapped, supportsTouchID else { throw WorkspaceError.invalid(L10n.text("请使用 PIN 解锁。")) }
        let header = try UnlockedVault.header(for: sealed)
        let key: SymmetricKey
        do { key = try biometrics.recover(wrapped, header: header) }
        catch { throw WorkspaceError.invalid(L10n.text("Touch ID 验证未完成，请重试或输入 PIN。")) }
        try Task.checkCancellation()
        let writer = UnlockedVault(storage: storage, biometrics: biometrics, header: header, key: key)
        let items = try writer.decrypt(sealed)
        return try await writer.receive(items, revision: revision)
    }

    private func record() async throws -> (Int64, Data, Data?) {
        try await storage.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT revision, sealed, biometric FROM vault_credentials") else {
                throw WorkspaceError.unavailable
            }
            return (row["revision"], row["sealed"], row["biometric"])
        }
    }

    public func readBackup(_ data: Data, pin: String) async throws -> [Credential] {
        try open(data, pin: pin).1
    }

    private func open(_ data: Data, pin: String) throws -> (UnlockedVault, [Credential]) {
        let header = try UnlockedVault.header(for: data)
        let writer = try UnlockedVault(storage: storage, biometrics: biometrics, pin: pin, header: header)
        return (writer, try writer.decrypt(data))
    }
}

private struct UnlockedVault: VaultWriter {
    static let prefix = Data("RecallVault/2\n".utf8)
    static let limit = 16 * 1024 * 1024
    let storage: Storage
    let biometrics: any VaultBiometrics
    let header: Data
    let key: SymmetricKey

    static func header(for sealed: Data) throws -> Data {
        let count = prefix.count + 16
        guard sealed.starts(with: prefix), sealed.count >= count + 28, sealed.count <= limit else {
            throw WorkspaceError.invalid(L10n.text("请选择使用 PIN 创建的凭据库备份。"))
        }
        return Data(sealed.prefix(count))
    }

    init(storage: Storage, biometrics: any VaultBiometrics, header: Data, key: SymmetricKey) {
        self.storage = storage
        self.biometrics = biometrics
        self.header = header
        self.key = key
    }

    init(storage: Storage, biometrics: any VaultBiometrics, pin: String, header: Data? = nil) throws {
        guard VaultPIN.valid(pin) else { throw WorkspaceError.invalid(L10n.text("请输入 4–8 位数字 PIN。")) }
        let header = header ?? Self.prefix + SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let salt = [UInt8](header.suffix(16))
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = pin.withCString { pointer in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pointer, pin.utf8.count,
                                  salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                  600_000, &bytes, 32)
        }
        guard status == kCCSuccess else { throw WorkspaceError.unavailable }
        self.init(storage: storage, biometrics: biometrics, header: header, key: SymmetricKey(data: bytes))
    }

    func decrypt(_ data: Data) throws -> [Credential] {
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(header.count))
            let clear = try AES.GCM.open(box, using: key, authenticating: header)
            let items = try JSONDecoder().decode([Credential].self, from: clear)
            try Self.validate(items)
            return items
        } catch { throw WorkspaceError.invalid(L10n.text("PIN 不正确或凭据库已损坏。")) }
    }

    func configure(pin: String?, touchID: Bool, revision: Int64) async throws -> VaultSnapshot {
        let items = try decrypt(await backup(revision: revision))
        let writer = try pin.map { try UnlockedVault(storage: storage, biometrics: biometrics, pin: $0) } ?? self
        let wrapped: Data?
        do {
            wrapped = touchID ? try biometrics.protect(writer.key, header: writer.header) : nil
        } catch {
            throw WorkspaceError.invalid(L10n.text("未能启用 Touch ID，请重试或仅使用 PIN。"))
        }
        return try await writer.commit(items, revision: revision, updateAccess: true, wrapped: wrapped)
    }

    static func validate(_ items: [Credential]) throws {
        guard Set(items.map(\.id)).count == items.count else { throw WorkspaceError.invalid(L10n.text("凭据标识重复。")) }
        for item in items { try item.validate() }
    }

    func save(_ items: [Credential], revision: Int64) async throws -> VaultSnapshot {
        try await commit(items, revision: revision, updateAccess: false, wrapped: nil)
    }

    // The inbox and the encrypted book change together, including on first setup.
    func receive(_ items: [Credential], revision: Int64) async throws -> VaultSnapshot {
        try await storage.write { db in
            try Task.checkCancellation()
            let current = try Int64.fetchOne(db, sql: "SELECT revision FROM vault_credentials") ?? 0
            guard current == revision else { throw WorkspaceError.conflict }
            try VaultInbox.prepare(db, key: key)
            var merged = items
            let skipped = try VaultInbox.merge(db, key: key, into: &merged)
            if revision == 0 || merged.count != items.count {
                let sealed = try encrypt(merged)
                try Task.checkCancellation()
                if revision == 0 {
                    try db.execute(sql: "INSERT INTO vault_credentials (singleton, revision, sealed) VALUES (1, 1, ?)",
                                   arguments: [sealed])
                } else {
                    try db.execute(sql: "UPDATE vault_credentials SET sealed = ?, revision = revision + 1 WHERE revision = ?",
                                   arguments: [sealed, revision])
                    guard db.changesCount == 1 else { throw WorkspaceError.conflict }
                }
                return VaultSnapshot(items: merged, revision: revision + 1, writer: self, pendingCount: skipped)
            }
            return VaultSnapshot(items: items, revision: revision, writer: self, pendingCount: skipped)
        }
    }

    private func encrypt(_ items: [Credential]) throws -> Data {
        try Self.validate(items)
        let clear = try JSONEncoder().encode(items)
        guard let combined = try AES.GCM.seal(clear, using: key, authenticating: header).combined else {
            throw WorkspaceError.unavailable
        }
        let sealed = header + combined
        guard sealed.count <= Self.limit else { throw WorkspaceError.invalid(L10n.text("凭据库超过 16 MB。")) }
        return sealed
    }

    private func commit(_ items: [Credential], revision: Int64, updateAccess: Bool, wrapped: Data?) async throws -> VaultSnapshot {
        let sealed = try encrypt(items)
        try await storage.write { db in
            try Task.checkCancellation()
            guard try VaultInbox.pendingSize(db) <= Self.limit - sealed.count else {
                throw WorkspaceError.invalid(L10n.text("凭据库超过 16 MB。"))
            }
            if updateAccess {
                try VaultInbox.prepare(db, key: key)
                try db.execute(sql: "UPDATE vault_credentials SET sealed = ?, biometric = ?, revision = revision + 1 WHERE revision = ?",
                               arguments: [sealed, wrapped, revision])
            } else {
                try db.execute(sql: "UPDATE vault_credentials SET sealed = ?, revision = revision + 1 WHERE revision = ?",
                               arguments: [sealed, revision])
            }
            guard db.changesCount == 1 else { throw WorkspaceError.conflict }
        }
        return VaultSnapshot(items: items, revision: revision + 1, writer: self)
    }

    func backup(revision: Int64) async throws -> Data {
        try await storage.read { db in
            guard let bytes = try Data.fetchOne(db, sql: "SELECT sealed FROM vault_credentials WHERE revision = ?",
                                                arguments: [revision]) else { throw WorkspaceError.conflict }
            return bytes
        }
    }
}
