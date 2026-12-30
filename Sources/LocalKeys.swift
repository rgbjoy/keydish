import CryptoKit
import Foundation
import Security

enum LocalKeys {
    static func generate(signing: Bool) throws -> Credential {
        let data: Data
        if signing {
            data = Curve25519.Signing.PrivateKey().rawRepresentation
        } else {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw KeydishError("Secure generation failed. Nothing was saved.")
            }
            data = Data(bytes)
        }
        return try Credential(username: nil, value: data.base64EncodedString(), signing: signing)
    }

    private static func privateKey(_ credential: Credential) throws -> Curve25519.Signing.PrivateKey {
        guard credential.signing, let raw = Data(base64Encoded: credential.value),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
            throw denied("Choose a Keydish signing key.")
        }
        return key
    }

    static func publicKey(for credential: Credential) throws -> Data? {
        try credential.signing ? privateKey(credential).publicKey.rawRepresentation : nil
    }

    static func signature(for message: Data, using credential: Credential) throws -> Data {
        guard message.count <= 1_048_576 else { throw denied("Signing input exceeds 1 MiB.") }
        return try privateKey(credential).signature(for: message)
    }

    @MainActor static func perform(_ name: String, project: Project, sign: Bool, interactive: Bool) throws -> UUID {
        let prefs = try KeychainStore.preferences()
        try prefs.requireActive()
        let entry = try KeychainStore.entry(name, project: project, forAgent: true)
        guard entry.signing else { throw denied("Choose a Keydish signing key.") }
        if !sign {
            let data = try KeychainStore.locked {
                try project.recheck()
                guard prefs == (try KeychainStore.preferences()) else { throw KeychainStore.conflict }
                return try KeychainStore.publicKey(entry)
            }
            print(data.base64EncodedString())
            return entry.activityID
        }

        // Pre-4.1 keys could be silent. Only the owner can reissue those
        // permissions and reseal the same key under an authentication rule.
        guard entry.permissions.use == .ask else {
            throw denied("Review this key in the Mac app and save Ask every time before signing.")
        }
        let folder = try canonical(".")
        let gate = try entry.permissions.authorizeUse(folder: folder)
        let message = try Command.readBytes(.standardInput, limit: 1_048_576)
        let digest = SHA256.hash(data: message).map { String(format: "%02x", $0) }.joined()
        let consent = try Approval.request(gate, action: "Sign with \(name)?",
            detail: "Project  \(String(reflecting: project.description))\nEd25519 · \(message.count) bytes\nSHA-256  \(digest)",
            interactive: interactive)
        guard let context = consent.context else { throw denied("Signing requires owner approval.") }
        defer { context.invalidate() }
        let signature = try KeychainStore.locked {
            try project.recheck()
            guard prefs == (try KeychainStore.preferences()), folder.utf8.elementsEqual(try canonical(".").utf8),
                  entry == (try KeychainStore.entry(name, project: project, forAgent: true)),
                  try entry.permissions.authorizeUse(folder: folder) == gate else { throw KeychainStore.conflict }
            let credential = try KeychainStore.load(entry, context: context)
            return try self.signature(for: message, using: credential)
        }
        print(signature.base64EncodedString())
        return entry.activityID
    }
}
