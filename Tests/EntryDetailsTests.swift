#if KEYDISH_TESTS
import Foundation
import LocalAuthentication
import Security

extension Fixture {
    @MainActor static func entryDetailsTests() throws {
        guard let id = ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"],
              UUID(uuidString: id) != nil else { throw KeychainStore.conflict }
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }

        func refused(_ status: Int32, _ operation: () throws -> Entry) throws {
            do { _ = try operation() }
            catch let error as KeydishError where error.status == status { return }
            throw KeydishError("Expected the entry edit to be rejected.")
        }

        // Reproduce the old silent storage format only for a known generated
        // fixture. The edit must put the current authentication rule back.
        func simulateLegacyStorage(_ entry: Entry, _ value: Credential) throws {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.rgbjoy.keydish.tests." + id,
                kSecAttrAccount as String: entry.id
            ]
            let metadata = try JSONEncoder().encode(entry)
            let box = try ProtectedValue(value, metadata: metadata, gate: .allow)
            let fields = [kSecAttrGeneric as String: metadata, kSecValueData as String: try PropertyListEncoder().encode(box)]
            guard SecItemUpdate(query as CFDictionary, fields as CFDictionary) == errSecSuccess else {
                throw KeychainStore.conflict
            }
        }

        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let oldFolder = directory.appendingPathComponent("before")
        let newFolder = directory.appendingPathComponent("after")
        try fileManager.createDirectory(at: oldFolder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }
        let oldProject = try Project.at(oldFolder.path)
        let login = try Credential(username: "test.user", value: "disposable")
        let deadline = Date().addingTimeInterval(-60)
        let rules = Permissions(use: .timed, deadline: deadline, listed: false, delivery: .stdin,
                                shareUsername: false, program: try Program("/usr/bin/true"), folder: oldProject.root)
        let original = try KeychainStore.locked {
            try KeychainStore.save("before", login, rules, project: oldProject)
        }
        let occupied = try KeychainStore.locked {
            try KeychainStore.save("taken", login, rules, project: oldProject)
        }
        let takenGlobal = try KeychainStore.locked {
            try KeychainStore.save("before", login, rules, project: .global)
        }
        try refused(3) { try KeychainStore.change(original, .rename("taken"), context: context) }
        try refused(3) { try KeychainStore.change(original, .move(.global), context: context) }
        try refused(1) { try KeychainStore.change(original, .rename("bad name"), context: context) }
        for invalid in ["test\0hidden", String(repeating: "é", count: 257)] {
            try refused(1) { try KeychainStore.change(original, .details(note: invalid, rotationDate: nil), context: context) }
        }
        for item in [original, occupied, takenGlobal] { try KeychainStore.checkCurrent(item) }

        let now = Date(), today = Calendar.current.startOfDay(for: now)
        let details = try KeychainStore.change(original, .details(note: "Development only", rotationDate: today), context: context)
        precondition(details.revision != original.revision && details.activityID == original.activityID)
        precondition(details.rotationDue(at: now) && !details.rotationDue(at: today.addingTimeInterval(-1)))
        try refused(5) { try KeychainStore.change(original, .rename("stale"), context: context) }
        let renamed = try KeychainStore.change(details, .rename("after"), context: context)
        try refused(4) { try KeychainStore.entry(original.name, project: oldProject) }
        precondition(renamed.note == details.note && renamed.rotationDate == today)
        precondition(renamed.permissions == rules && renamed.activityID == original.activityID)
        precondition((try? renamed.permissions.authorizeUse(folder: oldProject.description)) == nil)

        try fileManager.moveItem(at: oldFolder, to: newFolder)
        let newProject = try Project.at(newFolder.path)
        let moved = try KeychainStore.change(renamed, .move(newProject), context: context)
        try refused(4) { try KeychainStore.entry(renamed.name, project: oldProject) }
        precondition(moved.permissions == rules && moved.project == newProject)
        let loaded = try KeychainStore.load(moved)
        precondition(loaded.value == login.value && loaded.username == login.username)
        let global = try KeychainStore.change(moved, .move(.global), context: context)
        try refused(4) { try KeychainStore.entry(moved.name, project: newProject) }
        precondition(global.activityID == original.activityID && global.permissions == rules)
        precondition(global.note == details.note && global.rotationDate == today)
        try fileManager.removeItem(at: newFolder)
        do {
            _ = try KeychainStore.change(global, .move(newProject), context: context)
            throw KeydishError("An unavailable destination was accepted.")
        } catch let problem as KeydishError where problem.status == 5 {}
        try KeychainStore.checkCurrent(global)
        let replacement = try KeychainStore.locked {
            try KeychainStore.save(global.name, login, rules, replacing: global)
        }
        precondition(replacement.activityID == original.activityID && replacement.rotationDate == today && replacement.note == details.note)
        let cleared = try KeychainStore.change(replacement, .details(note: nil, rotationDate: nil), context: context)
        precondition(cleared.note == nil && cleared.rotationDate == nil && !cleared.rotationDue(at: now))

        let project = try Project.current()
        let grant = try CommandGrant(program: Program("/usr/bin/true"), folder: canonical("."), project: project,
                                     args: ["--stdin", "remember", "--", "/usr/bin/true"],
                                     revision: KeychainStore.preferences().revision)
        guard let grant else { throw KeychainStore.conflict }
        let trusted = Permissions(use: .trusted, approval: .mac)
        let remembered = try KeychainStore.locked {
            try KeychainStore.save("remember", login, trusted, project: project, remembering: grant.issued())
        }
        let forgotten = try KeychainStore.change(remembered, .rename("forgotten"), context: context)
        precondition(forgotten.permissions == trusted && forgotten.permissions.readGate == .mac)
        precondition((try? KeychainStore.load(forgotten, context: context)) == nil)

        let spent = Permissions(use: .once, consumed: true, reveal: .mac)
        let used = try KeychainStore.locked { try KeychainStore.save("spent", login, spent, project: project) }
        try refused(5) { try KeychainStore.change(used, .rename("spent-renamed"), context: context) }
        try simulateLegacyStorage(used, login)
        let stillSpent = try KeychainStore.change(used, .rename("spent-renamed"), context: context)
        precondition(stillSpent.permissions == spent && (try? KeychainStore.load(stillSpent, context: context)) == nil)

        let key = try LocalKeys.generate(signing: true)
        var signing = Permissions(use: .ask, approval: .mac)
        signing.restrictToSigning()
        let signed = try KeychainStore.locked { try KeychainStore.save("signing", key, signing, project: project) }
        try simulateLegacyStorage(signed, key)
        let relocated = try KeychainStore.change(signed, .move(.global), context: context)
        let verified = try KeychainStore.publicKey(relocated)
        precondition(relocated.permissions == signing && signed.publicKey == verified)
        precondition((try? KeychainStore.load(relocated, context: context)) == nil)
        let inventory = try KeychainStore.inventory()
        precondition(inventory.damaged.isEmpty && inventory.entries.contains(relocated))
        print("Rename and move preserved credentials, limits and signing identity. Verified note metadata, reminders, revocation, stale edits and collisions.")
    }
}
#endif
