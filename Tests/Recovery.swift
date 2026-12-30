#if KEYDISH_TESTS
import Foundation
import LocalAuthentication
import Security

extension Fixture {
    // The caller authenticates the owner in the app. This fixture supplies a
    // noninteractive context so only unguarded disposable items can be opened.
    @MainActor static func recoveryTests() throws {
        guard let id = ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"],
              UUID(uuidString: id) != nil else { throw KeychainStore.conflict }
        let service = "com.rgbjoy.keydish.tests." + id
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }

        func query(_ item: Entry) -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: service, kSecAttrAccount as String: item.id]
        }
        func update(_ item: Entry, _ field: CFString, _ bytes: Data) throws {
            let status = SecItemUpdate(query(item) as CFDictionary, [field as String: bytes] as CFDictionary)
            guard status == errSecSuccess else { throw KeydishError("Could not prepare disposable recovery data.") }
        }
        func payload(_ item: Entry) throws -> Data {
            var request = query(item)
            request[kSecReturnData as String] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
                  let bytes = result as? Data else { throw KeychainStore.missing }
            return bytes
        }
        func damaged(_ item: Entry) throws -> DamagedEntry {
            let inventory = try KeychainStore.inventory()
            guard !inventory.entries.contains(where: { $0.id == item.id }),
                  let row = inventory.damaged.first(where: { $0.id == item.id }) else {
                throw KeydishError("Damaged entry was not isolated.")
            }
            return row
        }
        func expectBlocked(_ operation: () throws -> Void) throws {
            do { try operation() }
            catch let failure as KeydishError where failure.status == 5 { return }
            throw KeydishError("A damaged or stale record was accepted.")
        }

        let project = try Project.current(), other = try Project.at("/")
        precondition(project != other)
        let secret = try LocalKeys.generate(signing: false)
        let normal = Permissions(use: .always)
        var spent = Permissions(use: .once)
        spent.consumed = true
        let locked = Permissions(use: .ask, approval: .mac)
        try KeychainStore.locked {
            try KeychainStore.save("repair.test", secret, spent, project: project)
            try KeychainStore.save("repair.test", secret, normal, project: other)
            try KeychainStore.save("healthy", secret, normal, project: project)
            try KeychainStore.save("guarded-repair", secret, locked, project: project)
        }
        let original = try KeychainStore.entry("repair.test", project: project)
        let guarded = try KeychainStore.entry("guarded-repair", project: project)
        // A 4.0 spent entry used a silent device key. Reproduce that storage
        // format to exercise repair without simulating an owner's Touch ID.
        try expectBlocked { _ = try KeychainStore.load(original, context: context) }
        let freshBox = try PropertyListDecoder().decode(ProtectedValue.self, from: payload(original))
        let legacyBox = try ProtectedValue(secret, metadata: freshBox.metadata, gate: .allow)
        try update(original, kSecValueData, PropertyListEncoder().encode(legacyBox))
        let originalBytes = try payload(original)
        let before = try KeychainStore.preferences()
        let invalid = Data("damaged".utf8)
        try update(original, kSecAttrGeneric, invalid)
        let stale = try damaged(original)
        precondition(stale.canRepair && stale.label == "\(project.id.prefix(8)) · repair.test")
        for (name, scope) in [("healthy", project), ("repair.test", other)] {
            let available = try KeychainStore.entry(name, project: scope, forAgent: true)
            let loaded = try KeychainStore.load(available)
            precondition(loaded.value == secret.value)
        }
        try expectBlocked { _ = try KeychainStore.entry(original.name, project: project, forAgent: true) }
        try expectBlocked { _ = try KeychainStore.load(original) }
        try expectBlocked { try KeychainStore.locked { try KeychainStore.remove(original) } }
        try expectBlocked {
            try KeychainStore.locked { try KeychainStore.save(original.name, secret, normal, replacing: original) }
        }
        do {
            try KeychainStore.locked { try KeychainStore.save(original.name, secret, normal, project: project) }
            throw KeydishError("An existing damaged entry was replaced.")
        } catch let failure as KeydishError where failure.status == 3 {}

        // Even a correctly sealed value with the same name in another project
        // cannot supply repair data. A previously reviewed snapshot is stale.
        let alternate = try KeychainStore.entry(original.name, project: other)
        try update(original, kSecValueData, payload(alternate))
        let wrongScope = try damaged(original)
        precondition(!wrongScope.canRepair)
        try expectBlocked { try KeychainStore.repair(wrongScope, context: context) }
        try expectBlocked { try KeychainStore.repair(stale, context: context) }
        try update(original, kSecValueData, originalBytes)
        try update(original, kSecAttrGeneric, Data("new damage".utf8))
        try expectBlocked { try KeychainStore.repair(stale, context: context) }
        let current = try damaged(original)
        try KeychainStore.repair(current, context: context)
        try expectBlocked { try KeychainStore.repair(current, context: context) }
        let restored = try KeychainStore.entry(original.name, project: project)
        let after = try KeychainStore.preferences(), restoredBytes = try payload(restored)
        precondition(restored == original && after == before && restoredBytes == originalBytes)
        try expectBlocked { _ = try restored.permissions.authorizeUse(folder: "/") }

        // A valid index with different policy must also be isolated, even
        // though it decodes and has the correct account and project.
        var mismatched = original
        mismatched.permissions = normal
        try update(original, kSecAttrGeneric, JSONEncoder().encode(mismatched))
        let mismatch = try damaged(original)
        precondition(mismatch.canRepair)
        try expectBlocked { _ = try KeychainStore.entry(original.name, project: project, forAgent: true) }
        try expectBlocked { _ = try KeychainStore.load(mismatched) }
        try KeychainStore.repair(mismatch, context: context)
        let checked = try KeychainStore.entry(original.name, project: project)
        precondition(checked == original)

        // A readable envelope alone is insufficient. The protected value must
        // open successfully and authenticate its metadata before any update.
        try update(guarded, kSecAttrGeneric, invalid)
        let protected = try damaged(guarded)
        precondition(protected.canRepair)
        try expectBlocked { try KeychainStore.repair(protected, context: context) }
        _ = try damaged(guarded)
        try update(original, kSecAttrGeneric, invalid)
        var form = try PropertyListSerialization.propertyList(from: originalBytes, format: nil) as! [String: Any]
        var ciphertext = form["ciphertext"] as! Data
        ciphertext[ciphertext.startIndex] ^= 1
        form["ciphertext"] = ciphertext
        let altered = try PropertyListSerialization.data(fromPropertyList: form, format: .binary, options: 0)
        try update(original, kSecValueData, altered)
        let unauthenticated = try damaged(original)
        try expectBlocked { try KeychainStore.repair(unauthenticated, context: context) }
        _ = try damaged(original)
        let remaining = try payload(original)
        precondition(remaining == altered)
        try update(original, kSecValueData, invalid)
        let unreadable = try damaged(original)
        let healthy = try KeychainStore.inventory().entries
        precondition(!unreadable.canRepair && healthy.contains(alternate))
        print("Damaged records isolated. Verified repair preserved sealed bytes and spent access. Stale, foreign and unauthenticated repairs refused.")
    }
}
#endif
