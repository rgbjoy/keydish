import CryptoKit
import CryptoTokenKit
import Foundation
import LocalAuthentication
import Security

// Keychain stores the wrapped device-bound key and ciphertext. CryptoKit handles
// the entire encryption protocol. The serialized entry is authenticated as-is.
struct ProtectedValue: Codable {
    let metadata: Data
    private let deviceKey: Data
    private let encapsulatedKey: Data
    private let ciphertext: Data

    private typealias DeviceKey = SecureEnclave.P256.KeyAgreement.PrivateKey
    private static let info = Data("com.rgbjoy.keydish.v4.credential".utf8)
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    private static func newKey(for gate: Gate) throws -> DeviceKey {
        let flags: SecAccessControlCreateFlags
        switch gate {
        case .touch: flags = [.privateKeyUsage, .biometryCurrentSet]
        case .mac: flags = [.privateKeyUsage, .userPresence]
        case .allow: flags = [.privateKeyUsage]
        case .deny: throw denied("No storage policy selected.")
        }
        guard SecureEnclave.isAvailable, let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, flags, nil
        ) else { throw denied("Secure Enclave protection is unavailable.") }
        // Retry only a transient token service disconnect before anything is saved.
        // Never retry authentication, command execution or signing.
        do {
            return try DeviceKey(compactRepresentable: false, accessControl: access)
        } catch let error as TKError where error.code == .communicationError {
            Thread.sleep(forTimeInterval: 0.2)
            return try DeviceKey(compactRepresentable: false, accessControl: access)
        }
    }

    init(_ credential: Credential, metadata: Data, gate: Gate) throws {
        do {
            let key = try Self.newKey(for: gate)
            var sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: Self.suite, info: Self.info)
            self.metadata = metadata
            deviceKey = key.dataRepresentation
            encapsulatedKey = sender.encapsulatedKey
            ciphertext = try sender.seal(PropertyListEncoder().encode(credential), authenticating: metadata)
        } catch {
            throw denied("Could not protect the value on this Mac. Nothing was saved.")
        }
    }

    func open(context: LAContext?) throws -> Credential {
        let authentication = context ?? LAContext()
        if context == nil { authentication.interactionNotAllowed = true }
        do {
            let key = try DeviceKey(dataRepresentation: deviceKey, authenticationContext: authentication)
            var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: Self.suite, info: Self.info,
                                               encapsulatedKey: encapsulatedKey)
            let bytes = try recipient.open(ciphertext, authenticating: metadata)
            return try PropertyListDecoder().decode(Credential.self, from: bytes)
        } catch {
            throw denied("This Mac could not unlock the value. Check your authentication and try again.")
        }
    }
}
