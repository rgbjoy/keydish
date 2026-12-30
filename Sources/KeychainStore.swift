import Foundation
import LocalAuthentication
import Security

struct KeydishError: LocalizedError {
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
            throw KeydishError("Use nonempty text without NUL bytes. The limit is \(limit) UTF-8 bytes.")
        }
    }
}

struct Entry: Identifiable, Equatable, Codable {
    let name: String
    let isLogin: Bool
    var permissions: Permissions
    var revision = UUID()
    var id: String { name }
    var kind: String { isLogin ? "Login" : "Secret" }
    var icon: String { isLogin ? "person.crop.circle" : "key" }
}

private struct Payload: Codable {
    let entry: Entry
    let credential: Credential
}

enum KeychainStore {
    // A distinct service prevents old clients from opening new, restricted items.
    #if KEYDISH_TESTS
    private static let service = "com.rgbjoy.keydish.tests." + ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"]!
    #else
    private static let service = "com.rgbjoy.keydish.v2"
    #endif
    private static let initial = Preferences()
    private static let settingsKey = "preferences"
    static let changed = Notification.Name("com.rgbjoy.keydish.v2.changed")
    static func notify() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    // Serialize the final check, grant consumption and launch across app and CLI
    // processes. Never hold this lock during authentication or the child's run.
    static func locked<T>(_ work: () throws -> T) throws -> T {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { throw denied("Home folder unavailable.") }
        let dir = URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Library/Application Support/com.rgbjoy.keydish")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw denied("Cannot coordinate access.") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw denied("Cannot lock the Keychain store.") }
        defer { flock(descriptor, LOCK_UN) }
        return try work()
    }

    static func isValid(_ name: String) -> Bool {
        guard (1...64).contains(name.utf8.count), let first = name.utf8.first else { return false }
        func alphaNumeric(_ c: UInt8) -> Bool { (97...122).contains(c) || (48...57).contains(c) }
        return alphaNumeric(first) && name.utf8.allSatisfy { alphaNumeric($0) || [45,46,95].contains($0) }
    }

    static func validate(_ name: String) throws {
        guard isValid(name) else {
            throw KeydishError("Start the name with a lowercase letter or digit. Use a–z, 0–9, dot, dash or underscore, up to 64 characters.")
        }
    }

    private static func query(_ name: String? = nil, settings: Bool = false) throws -> [String: Any] {
        var dict: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: settings ? service + ".settings" : service
        ]
        if let name {
            try validate(name)
            dict[kSecAttrAccount as String] = name
        }
        return dict
    }

    static let missing = KeydishError("No accessible entry with that name.", status: 4)
    static let conflict = denied("Keydish entries or permissions changed. Check the current permissions and try again.")

    private static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecDuplicateItem: throw KeydishError("That name is unavailable.", status: 3)
        case errSecItemNotFound: throw missing
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw KeydishError("Keychain access denied. Unlock your login keychain and check access for Keydish.")
        default: throw KeydishError("Keychain operation failed (OSStatus \(status)).")
        }
    }

    private static func data(_ name: String, settings: Bool = false) throws -> Data? {
        var request = try query(name, settings: settings)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let value = result as? Data else { throw denied("Invalid item data.") }
        return value
    }

    static func preferences() throws -> Preferences {
        guard let raw = try data(settingsKey, settings: true) else { return initial }
        guard let prefs = try? JSONDecoder().decode(Preferences.self, from: raw), prefs.initialized else {
            throw denied("Permissions could not be read. Access is blocked.")
        }
        try prefs.defaults.validate(template: true)
        return prefs
    }

    static func configure(_ requested: Preferences, from previous: Preferences) throws {
        try locked {
            guard previous == (try preferences()) else { throw conflict }
            var next = requested
            try next.defaults.validate(template: true)
            next.revision = UUID()
            next.initialized = true
            let query = try query(settingsKey, settings: true)
            let fields: [String: Any] = [
                kSecAttrLabel as String: "Keydish permissions",
                kSecValueData as String: try JSONEncoder().encode(next)
            ]
            if previous.initialized {
                try check(SecItemUpdate(query as CFDictionary, fields as CFDictionary))
            } else {
                try check(SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil))
            }
        }
        notify()
    }

    static func entries() throws -> [Entry] {
        var request = try query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let rows = result as? [[String: Any]] else { throw denied("Could not read entry names.") }
        return try rows.map { row -> Entry in
            guard let raw = row[kSecAttrGeneric as String] as? Data,
                  let entry = try? JSONDecoder().decode(Entry.self, from: raw),
                  row[kSecAttrAccount as String] as? String == entry.name, isValid(entry.name) else {
                throw denied("A permission record is unreadable. Access is blocked.")
            }
            try entry.permissions.validate()
            return entry
        }.sorted { $0.name < $1.name }
    }

    static func entry(_ name: String, forAgent: Bool = false) throws -> Entry {
        try validate(name)
        guard let entry = try entries().first(where: { $0.name == name }),
              !forAgent || entry.permissions.available else { throw missing }
        return entry
    }

    // The protected payload repeats the policy and revision. Never release data
    // or accept a mutation based on stale or inconsistent metadata.
    static func load(_ entry: Entry) throws -> Credential {
        guard let bytes = try data(entry.name),
              let payload = try? JSONDecoder().decode(Payload.self, from: bytes),
              payload.entry == entry, payload.entry.isLogin == (payload.credential.username != nil)
        else { throw conflict }
        return try Credential(username: payload.credential.username, value: payload.credential.value)
    }

    // Writers hold locked() and verify the previous snapshot immediately before writing.
    static func save(_ name: String, _ credential: Credential, _ permissions: Permissions, replacing prior: Entry? = nil) throws {
        try permissions.validate()
        if let prior {
            guard prior.name == name else { throw conflict }
            _ = try load(prior)
        }
        let request = try query(name)
        let entry = Entry(name: name, isLogin: credential.username != nil, permissions: permissions)
        guard entry.isLogin || permissions.delivery != .username else { throw denied("Username access requires a login.") }
        let attributes: [String: Any] = [
            kSecAttrLabel as String: "Keydish · \(name)",
            kSecAttrDescription as String: "Keydish \(entry.kind.lowercased())",
            kSecAttrGeneric as String: try JSONEncoder().encode(entry),
            kSecValueData as String: try JSONEncoder().encode(Payload(entry: entry, credential: credential))
        ]
        if prior != nil {
            try check(SecItemUpdate(request as CFDictionary, attributes as CFDictionary))
        } else {
            try check(SecItemAdd(request.merging(attributes) { _, new in new } as CFDictionary, nil))
        }
    }

    static func remove(_ entry: Entry) throws {
        _ = try load(entry)
        try check(SecItemDelete(try query(entry.name) as CFDictionary))
    }
}
