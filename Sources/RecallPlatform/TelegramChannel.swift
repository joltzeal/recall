import Foundation
import CryptoKit
import Security
import RecallContracts

public enum AssistantDigest {
    public static func materials(_ values: [BotMaterial]) throws -> String {
        let bytes = try JSONEncoder().encode(values.map { [$0.title, $0.text] })
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }
}

public struct TelegramChannel: BotChannel {
    public init() {}

    private func query(_ connection: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.recall.workspace.telegram",
         kSecAttrAccount as String: connection.uuidString]
    }

    public func configure(token: String, connection: UUID) async throws {
        guard token.wholeMatch(of: /[0-9]{4,20}:[a-zA-Z0-9_-]{20,128}/) != nil else {
            throw WorkspaceError.invalid(L10n.text("请检查 Telegram Bot Token 格式。"))
        }
        var item = query(connection)
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw WorkspaceError.invalid(L10n.text("无法保存到钥匙串。"))
        }
    }

    public func disconnect(_ connection: UUID) async {
        SecItemDelete(query(connection) as CFDictionary)
    }

    private func request(_ connection: UUID, method: String, body: [String: Any]) async throws -> Data {
        var item = query(connection)
        item[kSecReturnData as String] = true
        var output: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &output) == errSecSuccess,
              let data = output as? Data, let token = String(data: data, encoding: .utf8),
              let url = URL(string: "https://api.telegram.org/bot\(token)/\(method)") else {
            throw WorkspaceError.unavailable
        }
        var request = URLRequest(url: url, timeoutInterval: 40)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: PluginHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WorkspaceError.unavailable }
            return data
        } catch { throw WorkspaceError.unavailable }
    }

    private struct Envelope<T: Decodable>: Decodable { let result: T }
    private struct Sent: Decodable { let message_id: Int64 }
    private struct Update: Decodable {
        struct Peer: Decodable { let id: Int64; let type: String? }
        struct Message: Decodable {
            let chat: Peer
            let from: Peer?
            let text: String?
            let reply_to_message: Sent?
        }
        let update_id: Int64
        let message: Message?
    }

    public static func decode(_ data: Data, chat: Int64) throws -> [BotUpdate] {
        try JSONDecoder().decode(Envelope<[Update]>.self, from: data).result.map { update in
            guard let message = update.message, message.chat.type == "private",
                  message.chat.id == chat, message.from?.id == chat else {
                return BotUpdate(number: update.update_id, text: nil)
            }
            return BotUpdate(number: update.update_id, text: message.text, replyTo: message.reply_to_message?.message_id)
        }
    }

    public func receive(connection: UUID, chat: Int64, offset: Int64) async throws -> [BotUpdate] {
        let data = try await request(connection, method: "getUpdates",
                                     body: ["offset": offset, "timeout": 25, "limit": 20, "allowed_updates": ["message"]])
        return try Self.decode(data, chat: chat)
    }

    public func deliver(connection: UUID, chat: Int64, text: String) async throws -> Int64 {
        let data = try await request(connection, method: "sendMessage",
                                     body: ["chat_id": chat, "text": String(text.unicodeScalars.prefix(3600)),
                                            "link_preview_options": ["is_disabled": true]])
        return try JSONDecoder().decode(Envelope<Sent>.self, from: data).result.message_id
    }
}
