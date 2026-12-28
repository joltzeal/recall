import Foundation
import GRDB
import CryptoKit
import RecallContracts

/// Only the public recipient key is available to locked capture. The matching
/// private key is derived in memory after the vault has authenticated.
enum VaultInbox {
    static let migration = Migration("vault.003") { db in
        try db.execute(sql: """
            CREATE TABLE vault_recipient (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                public_key BLOB NOT NULL
            );
            CREATE TABLE vault_pending (
                id TEXT PRIMARY KEY NOT NULL,
                encapsulated BLOB NOT NULL,
                ciphertext BLOB NOT NULL,
                device_key BLOB
            )
            """)
    }

    private static let domain = Data("RecallVault/QuickCapture/1".utf8)

    private static func privateKey(_ key: SymmetricKey) throws -> Curve25519.KeyAgreement.PrivateKey {
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: domain, outputByteCount: 32)
        return try derived.withUnsafeBytes { try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data($0)) }
    }

    static func prepare(_ db: Database, key: SymmetricKey) throws {
        let bytes = try privateKey(key).publicKey.rawRepresentation
        let previous = try Data.fetchOne(db, sql: "SELECT public_key FROM vault_recipient")
        guard previous != bytes else { return }
        if previous != nil, try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM vault_pending WHERE device_key IS NULL)") == true {
            throw WorkspaceError.invalid(L10n.text("还有快速新建的凭据待合并，请重新解锁后再更改 PIN。"))
        }
        try db.execute(sql: """
            INSERT INTO vault_recipient (singleton, public_key) VALUES (1, ?)
            ON CONFLICT(singleton) DO UPDATE SET public_key = excluded.public_key
            """, arguments: [bytes])
    }

    static func pendingSize(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(length(ciphertext)), 0) FROM vault_pending") ?? 0
    }

    static func enqueue(_ item: Credential, in db: Database, limit: Int) throws {
        try item.validate()
        let clear = try JSONEncoder().encode(item)
        let id = item.id.uuidString
        let info = domain + Data(id.utf8)
        let deviceKey: Data?
        var sender: HPKE.Sender
        if let bytes = try Data.fetchOne(db, sql: "SELECT public_key FROM vault_recipient") {
            let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes)
            sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: info)
            deviceKey = nil
        } else {
            // Before first setup or first unlock after upgrade, use a device-bound
            // recipient. Its encoded representation can only be used on this Mac.
            guard SecureEnclave.isAvailable else {
                throw WorkspaceError.invalid(L10n.text("请先在凭据库设置 PIN 或解锁一次，再使用快速新建。"))
            }
            let recipient = try SecureEnclave.P256.KeyAgreement.PrivateKey()
            sender = try HPKE.Sender(recipientKey: recipient.publicKey, ciphersuite: .P256_SHA256_AES_GCM_256, info: info)
            deviceKey = recipient.dataRepresentation
        }
        let encrypted = try sender.seal(clear)
        let sealedSize = try Int.fetchOne(db, sql: "SELECT length(sealed) FROM vault_credentials") ?? 64
        guard try encrypted.count + pendingSize(db) <= limit - sealedSize else { throw WorkspaceError.invalid(L10n.text("凭据库超过 16 MB。")) }
        try db.execute(sql: """
            INSERT INTO vault_pending (id, encapsulated, ciphertext, device_key) VALUES (?, ?, ?, ?)
            """, arguments: [id, sender.encapsulatedKey, encrypted, deviceKey])
    }

    static func merge(_ db: Database, key: SymmetricKey, into items: inout [Credential]) throws -> Int {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM vault_pending ORDER BY rowid")
        var ids = Set(items.map(\.id))
        var skipped = 0
        for row in rows {
            try Task.checkCancellation()
            let id: String = row["id"]
            guard let item = try? open(row, key: key, id: id), ids.insert(item.id).inserted else {
                skipped += 1
                continue
            }
            items.append(item)
            try db.execute(sql: "DELETE FROM vault_pending WHERE id = ?", arguments: [id])
        }
        return skipped
    }

    private static func open(_ row: Row, key: SymmetricKey, id: String) throws -> Credential {
        let info = domain + Data(id.utf8)
        let encapsulated: Data = row["encapsulated"]
        let encrypted: Data = row["ciphertext"]
        var recipient: HPKE.Recipient
        if let bytes: Data = row["device_key"] {
            let deviceKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: bytes)
            recipient = try HPKE.Recipient(privateKey: deviceKey, ciphersuite: .P256_SHA256_AES_GCM_256,
                                           info: info, encapsulatedKey: encapsulated)
        } else {
            recipient = try HPKE.Recipient(privateKey: privateKey(key), ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                           info: info, encapsulatedKey: encapsulated)
        }
        let item = try JSONDecoder().decode(Credential.self, from: recipient.open(encrypted))
        guard item.id.uuidString == id else { throw WorkspaceError.invalid(L10n.text("暂存凭据标识不匹配。")) }
        try item.validate()
        return item
    }
}
