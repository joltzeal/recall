import Foundation
import CryptoKit
import LocalAuthentication
import Security
import RecallContracts

protocol VaultBiometrics: Sendable {
    var available: Bool { get }
    func protect(_ key: SymmetricKey, header: Data) throws -> Data
    func recover(_ data: Data, header: Data) throws -> SymmetricKey
}

struct VaultTouchID: VaultBiometrics {
    private struct Envelope: Codable {
        let deviceKey: Data
        let encapsulatedKey: Data
        let sealed: Data
    }

    var available: Bool {
        let context = LAContext()
        return SecureEnclave.isAvailable && context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }

    func protect(_ key: SymmetricKey, header: Data) throws -> Data {
        guard available,
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], nil) else {
            throw WorkspaceError.unavailable
        }
        let deviceKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        var sender = try HPKE.Sender(recipientKey: deviceKey.publicKey, ciphersuite: .P256_SHA256_AES_GCM_256, info: header)
        let sealed = try key.withUnsafeBytes { try sender.seal(Data($0)) }
        let envelope = Envelope(deviceKey: deviceKey.dataRepresentation, encapsulatedKey: sender.encapsulatedKey,
                                sealed: sealed)
        let data = try JSONEncoder().encode(envelope)
        // Verify a full device round trip before committing the enrollment.
        guard try recover(data, header: header) == key else { throw WorkspaceError.unavailable }
        return data
    }

    func recover(_ data: Data, header: Data) throws -> SymmetricKey {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let context = LAContext()
        context.localizedReason = L10n.text("解锁 Recall 本地凭据库")
        context.localizedFallbackTitle = ""
        defer { context.invalidate() }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: envelope.deviceKey,
                                                               authenticationContext: context)
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256,
                                           info: header, encapsulatedKey: envelope.encapsulatedKey)
        let bytes = try recipient.open(envelope.sealed)
        guard bytes.count == 32 else { throw WorkspaceError.unavailable }
        return SymmetricKey(data: bytes)
    }
}
