import Foundation
import LocalAuthentication
import OpenDirectory
import RecallContracts
import Security

protocol ProximityLoginStore: Sendable {
    func store(_ password: String, for login: ProximityLogin) async throws
    func read(_ login: ProximityLogin) async throws -> String
    func remove(_ login: ProximityLogin) async throws
}

/// Keychain and directory requests may block. Keep them off the main actor.
actor MacProximityLoginStore: ProximityLoginStore {
    private func query(_ login: ProximityLogin) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.recall.workspace.proximity",
         kSecAttrAccount as String: "\(NSUserName())/\(login.deviceID)/\(login.id)",
         kSecAttrSynchronizable as String: false]
    }

    func store(_ password: String, for login: ProximityLogin) throws {
        do {
            let node = try ODNode(session: .default(), type: ODNodeType(kODNodeTypeLocalNodes))
            let user = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
            try user.verifyPassword(password)
        } catch {
            throw WorkspaceError.invalid(L10n.text("无法验证当前账户的 Mac 登录密码，请检查后重试。"))
        }

        // Each update gets a fresh reference so a failed preference write can be rolled back.
        var item = query(login)
        item[kSecAttrLabel as String] = "Recall · Proximity"
        item[kSecValueData as String] = Data(password.utf8)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw WorkspaceError.invalid(L10n.text("无法将登录密码保存到本机钥匙串。"))
        }
    }

    func read(_ login: ProximityLogin) throws -> String {
        var request = query(login)
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let password = String(data: data, encoding: .utf8),
              !password.isEmpty else {
            throw WorkspaceError.invalid(L10n.text("无法读取登录密码，请重新设置。"))
        }
        return password
    }

    func remove(_ login: ProximityLogin) throws {
        let status = SecItemDelete(query(login) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw WorkspaceError.invalid(L10n.text("无法从本机钥匙串移除登录密码。"))
        }
    }
}
