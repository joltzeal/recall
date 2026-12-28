import Foundation
import Security
import RecallContracts

enum XPostToken {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.recall.workspace.x-api",
         kSecAttrAccount as String: "app-bearer"]
    }

    static func store(_ token: String?) throws {
        guard let token else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw WorkspaceError.invalid(L10n.text("无法移除 X API 令牌。"))
            }
            return
        }
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4096).contains(value.utf8.count), value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw WorkspaceError.invalid(L10n.text("请仅填写 Bearer 令牌值。"))
        }
        let fields: [String: Any] = [kSecValueData as String: Data(value.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WorkspaceError.invalid(L10n.text("无法将 X API 令牌保存到钥匙串。")) }
    }

    static func request(_ url: URL) async throws -> PublicResponse {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var output: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &output) == errSecSuccess,
              let data = output as? Data, let token = String(data: data, encoding: .utf8) else {
            throw WorkspaceError.invalid(L10n.text("请在「浏览器与网页」中配置 X API 令牌并允许读取钥匙串。"))
        }
        return try await PublicReader.xAPI(url, token: token)
    }
}
