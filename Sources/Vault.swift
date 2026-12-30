import Foundation
import LocalAuthentication
import Security

struct VaultError: LocalizedError {
    let message: String
    let status: Int32
    init(_ message: String, status: Int32 = 1) {
        self.message = message
        self.status = status
    }
    var errorDescription: String? { message }
}

struct Credential: Codable {
    let username: String?
    let value: String

    init(username: String?, value: String) throws {
        try Self.validate(value, limit: 12 * 1024)
        if let username { try Self.validate(username, limit: 512) }
        self.username = username
        self.value = value
    }

    static func validate(_ text: String, limit: Int) throws {
        guard !text.isEmpty, text.utf8.count <= limit, !text.utf8.contains(0) else {
            throw VaultError("Use nonempty text without NUL bytes. The limit is \(limit) UTF-8 bytes.")
        }
    }
}

struct Entry: Identifiable, Hashable {
    let name: String
    let isLogin: Bool
    var id: String { name }
    var kind: String { isLogin ? "Login" : "Secret" }
    var icon: String { isLogin ? "person.crop.circle" : "key" }
}

enum Vault {
    // Use a dedicated service in the local file-based login keychain. No iCloud sync.
    private static let service = "com.rgbjoy.agent-vault.v1"
    private static let loginDescription = "Agent Vault login"

    static func isValid(_ name: String) -> Bool {
        guard (1...64).contains(name.utf8.count), let first = name.utf8.first else { return false }
        func alphaNumeric(_ c: UInt8) -> Bool { (97...122).contains(c) || (48...57).contains(c) }
        return alphaNumeric(first) && name.utf8.allSatisfy { alphaNumeric($0) || [45,46,95].contains($0) }
    }

    static func validate(_ name: String) throws {
        guard isValid(name) else {
            throw VaultError("Start the name with a lowercase letter or digit. Use a–z, 0–9, dot, dash or underscore, up to 64 characters.")
        }
    }

    private static func query(_ name: String? = nil) throws -> [String: Any] {
        var dict: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let name {
            try validate(name)
            dict[kSecAttrAccount as String] = name
        }
        return dict
    }

    private static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecDuplicateItem: throw VaultError("This name already exists. Use Replace to change it.", status: 3)
        case errSecItemNotFound: throw VaultError("No entry with that name.", status: 4)
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw VaultError("Keychain access denied. Unlock your login keychain and check access for Agent Vault.")
        default: throw VaultError("Keychain operation failed (OSStatus \(status)).")
        }
    }

    static func entries() throws -> [Entry] {
        var request = try query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let rows = result as? [[String: Any]] else { throw VaultError("Could not read entry names.") }
        return rows.compactMap { row -> Entry? in
            guard let name = row[kSecAttrAccount as String] as? String, isValid(name) else { return nil }
            return Entry(name: name, isLogin: row[kSecAttrDescription as String] as? String == loginDescription)
        }.sorted { $0.name < $1.name }
    }

    static func has(_ name: String) throws -> Bool {
        var request = try query(name)
        request[kSecReturnAttributes as String] = true
        let status = SecItemCopyMatching(request as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    static func load(_ name: String) throws -> Credential {
        var request = try query(name)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        try check(SecItemCopyMatching(request as CFDictionary, &result))
        guard let data = result as? Data,
              let decoded = try? JSONDecoder().decode(Credential.self, from: data) else {
            throw VaultError("Unrecognized Keychain item.")
        }
        return try Credential(username: decoded.username, value: decoded.value)
    }

    static func save(_ name: String, _ credential: Credential, replacing: Bool) throws {
        let request = try query(name)
        let attributes: [String: Any] = [
            kSecAttrLabel as String: "Agent Vault · \(name)",
            kSecAttrDescription as String: credential.username == nil ? "Agent Vault secret" : loginDescription,
            kSecValueData as String: try JSONEncoder().encode(credential)
        ]
        if replacing {
            try check(SecItemUpdate(request as CFDictionary, attributes as CFDictionary))
        } else {
            try check(SecItemAdd(request.merging(attributes) { _, new in new } as CFDictionary, nil))
        }
    }

    static func remove(_ name: String) throws {
        try check(SecItemDelete(try query(name) as CFDictionary))
    }
}

enum Fingerprint {
    static let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
    static func context() throws -> LAContext {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        guard context.canEvaluatePolicy(policy, error: nil), context.biometryType == .touchID else {
            throw VaultError("Touch ID is unavailable or locked. Enable Touch ID on this Mac to reveal a value.")
        }
        return context
    }
}
