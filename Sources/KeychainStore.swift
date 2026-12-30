import Foundation
import LocalAuthentication
import Security

struct KeydishError: LocalizedError {
    let message: String
    let status: Int32
    let needsRecovery: Bool
    init(_ message: String, status: Int32 = 1, needsRecovery: Bool = false) {
        self.needsRecovery = needsRecovery
        self.message = message
        self.status = status
    }
    var errorDescription: String? { message }
}

struct Credential: Codable {
    let username: String?
    let value: String
    let signing: Bool

    init(username: String?, value: String, signing: Bool = false) throws {
        self.signing = signing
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
    let project: Project
    let isLogin: Bool
    let signing: Bool
    let publicKey: Data?
    var permissions: Permissions
    var revision = UUID()
    // Older entries already have a unique revision. Carry that identity over
    // on the first rewrite, even when the project and Keychain account change.
    var historyID: UUID?
    var activityID: UUID { historyID ?? revision }
    var note: String?
    var rotationDate: Date?
    var id: String { project.account(name) }
    var kind: String { signing ? "Signing key" : isLogin ? "Login" : "Secret" }
    var icon: String { signing ? "signature" : isLogin ? "person.crop.circle" : "key" }

    static let noteLimit = 512
    static func validNote(_ value: String) -> Bool {
        value.utf8.count <= noteLimit && value.unicodeScalars.allSatisfy {
            $0 == "\n" || !CharacterSet.controlCharacters.contains($0)
        }
    }

    func rotationDue(at now: Date) -> Bool {
        guard let rotationDate else { return false }
        return Calendar.current.compare(rotationDate, to: now, toGranularity: .day) != .orderedDescending
    }
}

enum EntryChange {
    case rename(String)
    case move(Project)
    case details(note: String?, rotationDate: Date?)
}

// Never use a damaged record's project path or Keychain label in an alert.
// These snapshots are only retained while the app offers a possible repair.
struct DamagedEntry: Identifiable, Equatable {
    let id: String
    fileprivate let index: Data?
    fileprivate let sealed: Data?
    var canRepair: Bool { sealed != nil }
    var label: String {
        let parts = id.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, KeychainStore.isValid(String(parts[1])),
              parts[0] == "global" || KeychainStore.isProjectID(String(parts[0])) else {
            return "Unidentified entry"
        }
        let scope = parts[0] == "global" ? "Global" : String(parts[0].prefix(8))
        return "\(scope) · \(parts[1])"
    }
}

enum KeychainStore {
    // A distinct service prevents old clients from opening new, restricted items.
    #if KEYDISH_TESTS
    private static let service = "com.rgbjoy.keydish.tests." + ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"]!
    #else
    private static let service = "com.rgbjoy.keydish.v4"
    #endif
    private static let initial = Preferences()
    private static let settingsKey = "preferences"
    private static let markerKey = "initialized"
    private static let recovery = KeydishError("Permissions need recovery. Commands are blocked.", status: 5, needsRecovery: true)
    static let changed = Notification.Name(service + ".changed")
    static func notify() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    // Serialize the final check, grant consumption and launch across app and CLI
    // processes. Never hold this lock during authentication or the child's run.
    @discardableResult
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

    private static func exists(_ name: String? = nil, settings: Bool = false) throws -> Bool {
        let request = try query(name, settings: settings)
        let status = SecItemCopyMatching(request as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    // Initialization is durable even when the last credential is removed.
    // Never interpret missing policy on an existing store as a fresh install.
    static func preferences() throws -> Preferences {
        guard let raw = try data(settingsKey, settings: true) else {
            if try exists(markerKey, settings: true) || exists() { throw recovery }
            return initial
        }
        guard let prefs = try? JSONDecoder().decode(Preferences.self, from: raw), prefs.initialized,
              (try? prefs.defaults.validate(template: true)) != nil else { throw recovery }
        return prefs
    }

    private static func writePreferences(_ requested: Preferences, updating: Bool) throws {
        var next = requested
        try next.defaults.validate(template: true)
        next.revision = UUID()
        next.initialized = true
        if try !exists(markerKey, settings: true) {
            var marker = try query(markerKey, settings: true)
            marker[kSecAttrLabel as String] = "Keydish initialized"
            marker[kSecValueData as String] = Data([1])
            try check(SecItemAdd(marker as CFDictionary, nil))
        }
        let request = try query(settingsKey, settings: true)
        let fields: [String: Any] = [
            kSecAttrLabel as String: "Keydish permissions",
            kSecValueData as String: try JSONEncoder().encode(next)
        ]
        if updating {
            try check(SecItemUpdate(request as CFDictionary, fields as CFDictionary))
        } else {
            try check(SecItemAdd(request.merging(fields) { _, new in new } as CFDictionary, nil))
        }
    }

    static func configure(_ requested: Preferences, from previous: Preferences) throws {
        try locked {
            guard previous == (try preferences()) else { throw conflict }
            try writePreferences(requested, updating: previous.initialized)
        }
        notify()
    }

    // Called only by the owner-authenticated recovery action. Never reset valid settings.
    static func recoverPaused() throws {
        try locked {
            do {
                _ = try preferences()
                throw conflict
            } catch let problem as KeydishError where problem.needsRecovery {
                var restored = Preferences()
                restored.paused = true
                restored.create = .deny
                restored.generate = .deny
                try writePreferences(restored, updating: exists(settingsKey, settings: true))
            }
        }
        notify()
    }

    // One bounded local Keychain item, separate from credentials and settings.
    static func activity() throws -> [Activity] {
        guard let raw = try data("activity", settings: true) else { return [] }
        return try JSONDecoder().decode([Activity].self, from: raw)
    }

    static func record(_ event: Activity) throws {
        try locked {
            var history = try activity()
            let updating = !history.isEmpty
            history.insert(event, at: 0)
            history = Array(history.prefix(50))
            let encoder = JSONEncoder()
            while try encoder.encode(history).count > 12 * 1024 && history.count > 1 {
                history.removeLast()
            }
            let request = try query("activity", settings: true)
            let fields: [String: Any] = [
                kSecAttrLabel as String: "Keydish activity",
                kSecValueData as String: try encoder.encode(history)
            ]
            if updating {
                try check(SecItemUpdate(request as CFDictionary, fields as CFDictionary))
            } else {
                try check(SecItemAdd(request.merging(fields) { _, new in new } as CFDictionary, nil))
            }
        }
    }

    fileprivate static func isProjectID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // Apply the same checks to the public index and the copy authenticated by
    // the sealed value. A project may have moved since the entry was created.
    private static func decode(_ raw: Data?, account: String) -> Entry? {
        guard let raw, let entry = try? JSONDecoder().decode(Entry.self, from: raw),
              isValid(entry.name), account.utf8.elementsEqual(entry.id.utf8),
              entry.note.map(Entry.validNote) != false,
              entry.signing ? entry.publicKey?.count == 32 && !entry.isLogin : entry.publicKey == nil,
              entry.isLogin || entry.permissions.delivery != .username,
              (try? entry.permissions.validate(signing: entry.signing)) != nil else { return nil }
        let p = entry.permissions
        if entry.project.root != nil {
            guard isProjectID(entry.project.id) else { return nil }
        } else if entry.project != .global { return nil }
        let paths = [entry.project.root, p.program?.path, p.folder, p.trusted?.path, p.trusted?.scope?.folder]
        for path in paths.compactMap({ $0 }) {
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        }
        if let scope = p.trusted?.scope {
            guard scope.argumentCount >= 0, scope.variableCount >= 0, scope.parent.pid > 1,
                  scope.parent.seconds > 0, scope.parent.microseconds < 1_000_000,
                  p.trusted?.issuedAt != nil, p.trusted?.startTicks != nil else { return nil }
        } else if p.trusted?.issuedAt != nil || p.trusted?.startTicks != nil { return nil }
        for date in [p.deadline, p.trusted?.issuedAt, entry.rotationDate].compactMap({ $0 }) {
            guard (Date.distantPast...Date.distantFuture).contains(date) else { return nil }
        }
        return entry
    }

    private static func rows(_ account: String? = nil) throws -> [[String: Any]] {
        var request = try query(account)
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let rows = result as? [[String: Any]] else { throw denied("Could not read entry names.") }
        return rows
    }

    private static func index(_ account: String) throws -> Data? {
        let matches = try rows(account)
        guard !matches.isEmpty else { throw missing }
        guard matches.count == 1, matches[0][kSecAttrAccount as String] as? String == account else { throw conflict }
        return matches[0][kSecAttrGeneric as String] as? Data
    }

    // This service uses the file-based macOS Keychain. Suppress its legacy
    // dialogs for the entire synchronous scan, then restore the previous mode.
    @MainActor static func inventory() throws -> (entries: [Entry], damaged: [DamagedEntry]) {
        var previous = DarwinBoolean(false)
        try check(SecKeychainGetUserInteractionAllowed(&previous))
        try check(SecKeychainSetUserInteractionAllowed(false))
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        var entries = [Entry](), damaged = [DamagedEntry]()
        let groups = Dictionary(grouping: try rows()) { $0[kSecAttrAccount as String] as? String ?? "" }
        for (account, matches) in groups {
            let raw = matches[0][kSecAttrGeneric as String] as? Data
            // Compare the exact bytes without opening the protected value.
            // An unreadable or ambiguous item must not hide its neighbors.
            var sealed: Data?
            if matches.count == 1, !account.isEmpty, let bytes = try? data(account),
               let box = try? PropertyListDecoder().decode(ProtectedValue.self, from: bytes),
               let entry = decode(box.metadata, account: account) {
                if box.metadata == raw {
                    entries.append(entry)
                    continue
                }
                sealed = bytes
            }
            damaged.append(DamagedEntry(id: account, index: raw, sealed: sealed))
        }
        entries.sort { ($0.project.description, $0.name) < ($1.project.description, $1.name) }
        damaged.sort { $0.id < $1.id }
        return (entries, damaged)
    }

    static func entry(_ name: String, project: Project, forAgent: Bool = false) throws -> Entry {
        try validate(name)
        let account = project.account(name)
        guard let entry = decode(try index(account), account: account),
              entry.project == project else { throw denied("Entry permissions are unreadable. Review this entry in Keydish.") }
        guard !forAgent || entry.permissions.available else { throw missing }
        // A preview must not report permission based on a mismatched index.
        if forAgent { _ = try record(for: entry) }
        return entry
    }

    private static func record(for entry: Entry) throws -> ProtectedValue {
        guard let bytes = try data(entry.id),
              let box = try? PropertyListDecoder().decode(ProtectedValue.self, from: bytes),
              try index(entry.id) == box.metadata,
              decode(box.metadata, account: entry.id) == entry else { throw conflict }
        return box
    }

    static func checkCurrent(_ entry: Entry) throws {
        _ = try record(for: entry)
    }

    static func publicKey(_ entry: Entry) throws -> Data {
        guard entry.signing, let key = entry.publicKey else { throw conflict }
        try checkCurrent(entry)
        return key
    }

    static func load(_ entry: Entry, context: LAContext? = nil) throws -> Credential {
        let box = try record(for: entry)
        return try verifiedCredential(box, entry, context: context)
    }

    private static func verifiedCredential(_ box: ProtectedValue, _ entry: Entry, context: LAContext?) throws -> Credential {
        guard entry.permissions.readGate == .allow || context != nil else {
            throw denied("Unlock this entry with owner authentication.")
        }
        let item = try box.open(context: context)
        guard item.signing == entry.signing, entry.isLogin == (item.username != nil),
              try LocalKeys.publicKey(for: item) == entry.publicKey else { throw conflict }
        return try Credential(username: item.username, value: item.value, signing: item.signing)
    }

    // Only the app's owner-authenticated repair action calls this. Verify the
    // exact sealed snapshot outside the lock, then recheck both copies under
    // the lock. Restore only the index, preserving all permissions and grants.
    static func repair(_ damaged: DamagedEntry, context: LAContext) throws {
        let prefs = try preferences()
        guard prefs.initialized, let bytes = damaged.sealed,
              let box = try? PropertyListDecoder().decode(ProtectedValue.self, from: bytes),
              let entry = decode(box.metadata, account: damaged.id),
              damaged.index != box.metadata else { throw conflict }
        _ = try verifiedCredential(box, entry, context: context)
        try locked {
            guard try preferences() == prefs, try index(entry.id) == damaged.index,
                  try data(entry.id) == bytes else { throw conflict }
            let attributes = [kSecAttrGeneric as String: box.metadata]
            try check(SecItemUpdate(try query(entry.id) as CFDictionary, attributes as CFDictionary))
        }
        notify()
    }

    // The owner has authenticated in the app. Confirm the new revision and
    // policy from the Keychain before the UI reports a completed change.
    static func changePermissions(_ prior: Entry, to requested: Permissions, context: LAContext) throws {
        var next = requested
        next.trusted = nil
        try locked {
            let credential = try load(prior, context: context)
            try save(prior.name, credential, next, replacing: prior)
            let saved = try entry(prior.name, project: prior.project)
            guard saved.revision != prior.revision, saved.permissions == next else { throw conflict }
            _ = try record(for: saved)
        }
        notify()
    }

    // The app authenticates the owner for this exact change. A missing source
    // folder is expected when reconnecting a project after a move.
    static func change(_ prior: Entry, _ change: EntryChange, context: LAContext) throws -> Entry {
        var name = prior.name, scope = prior.project
        var note = prior.note, date = prior.rotationDate
        switch change {
        case .rename(let newName):
            try validate(newName)
            name = newName
        case .move(let destination):
            scope = destination
        case .details(let text, let reminder):
            guard text.map(Entry.validNote) != false else { throw KeydishError("Check the length and contents of the note.") }
            if let reminder, !(Date.distantPast...Date.distantFuture).contains(reminder) {
                throw KeydishError("Choose a valid reminder date.")
            }
            note = text
            date = reminder
        }
        guard name != prior.name || scope != prior.project || note != prior.note || date != prior.rotationDate else {
            throw KeydishError("No changes to save.")
        }
        let saved = try locked {
            let target = scope.account(name)
            if target != prior.id, try exists(target) {
                throw KeydishError("That name is already in use in this project.", status: 3)
            }
            let credential = try load(prior, context: context)
            let updated = try write(name, credential, prior.permissions, replacing: prior, scope: scope,
                                    note: note, rotationDate: date)
            let confirmed = try entry(name, project: scope)
            guard confirmed == updated else { throw conflict }
            try checkCurrent(confirmed)
            return confirmed
        }
        notify()
        return saved
    }

    // Writers hold locked() and verify the previous snapshot immediately before writing.
    @discardableResult
    static func save(_ name: String, _ credential: Credential, _ requested: Permissions, replacing prior: Entry? = nil,
                     project: Project? = nil, remembering: CommandGrant? = nil) throws -> Entry {
        guard let scope = prior?.project ?? project, project == nil || project == scope,
              prior == nil || prior?.name == name else { throw conflict }
        return try write(name, credential, requested, replacing: prior, scope: scope,
                         note: prior?.note, rotationDate: prior?.rotationDate, remembering: remembering)
    }

    private static func write(_ name: String, _ credential: Credential, _ requested: Permissions, replacing prior: Entry?,
                              scope: Project, note: String?, rotationDate: Date?, remembering: CommandGrant? = nil) throws -> Entry {
        try validate(name)
        // Every write revokes prior consent. Only a fresh Remember & Run may supply a grant.
        var permissions = requested
        permissions.trusted = remembering
        try permissions.validate(signing: credential.signing)
        // Read legacy signing policies for owner review, but never write one.
        if credential.signing {
            guard permissions.use == .ask || permissions.use == .blocked,
                  permissions.remove != .allow else {
                throw denied("Signing keys require owner approval for signing and removal.")
            }
        }
        if let prior {
            guard prior.signing == credential.signing else { throw conflict }
            if credential.signing {
                guard try LocalKeys.publicKey(for: credential) == prior.publicKey else {
                    throw denied("Signing keys cannot be replaced.")
                }
            }
            _ = try record(for: prior)
        }
        let entry = Entry(name: name, project: scope, isLogin: credential.username != nil,
                          signing: credential.signing, publicKey: try LocalKeys.publicKey(for: credential),
                          permissions: permissions, historyID: prior?.activityID, note: note, rotationDate: rotationDate)
        let metadata = try JSONEncoder().encode(entry)
        let box = try ProtectedValue(credential, metadata: metadata, gate: permissions.readGate)
        let request = try query(prior?.id ?? entry.id)
        guard entry.isLogin || permissions.delivery != .username else { throw denied("Username access requires a login.") }
        var attributes: [String: Any] = [
            kSecAttrLabel as String: "Keydish · \(scope.label) · \(name)",
            kSecAttrDescription as String: "Keydish \(entry.kind.lowercased())",
            kSecAttrGeneric as String: metadata,
            kSecValueData as String: try PropertyListEncoder().encode(box)
        ]
        let prefs = try preferences()
        if !prefs.initialized { try writePreferences(prefs, updating: false) }
        if let prior {
            if scope != prior.project, scope != .global {
                guard let root = scope.root, try Project.at(root) == scope else { throw conflict }
            }
            // Change the account and authenticated value in a single update.
            // A duplicate must leave both the old and destination items intact.
            if prior.id != entry.id { attributes[kSecAttrAccount as String] = entry.id }
            try check(SecItemUpdate(request as CFDictionary, attributes as CFDictionary))
        } else {
            try check(SecItemAdd(request.merging(attributes) { _, new in new } as CFDictionary, nil))
        }
        return entry
    }

    static func remove(_ entry: Entry) throws {
        _ = try record(for: entry)
        try check(SecItemDelete(try query(entry.id) as CFDictionary))
    }
}
