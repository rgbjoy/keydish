#if KEYDISH_TESTS && KEYDISH_AUTOMATIC_TESTS
import Foundation
import Security

extension Fixture {
    @MainActor static func automaticTests() throws {
        guard let id = ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"],
              UUID(uuidString: id) != nil else { throw KeychainStore.conflict }
        let project = try Project.current()
        let value = try LocalKeys.generate(signing: false)
        let now = Date()
        func policy(_ mode: UseMode) -> Permissions {
            Permissions(use: mode, approval: .mac, reveal: .mac).issued(at: now)
        }
        func expectDenial(_ action: () throws -> Void) throws {
            do { try action() }
            catch let failure as KeydishError where failure.status == 5 { return }
            throw KeydishError("Expected revocation to be refused.")
        }
        let program = try Program("/usr/bin/true")
        let baseline = try KeychainStore.preferences()
        try KeychainStore.configure(baseline, from: baseline)
        let prefs = try KeychainStore.preferences()
        guard let grant = try CommandGrant(program: program, folder: canonical("."), project: project,
                                           args: ["--stdin", "remember", "--", program.path],
                                           revision: prefs.revision)?.issued(at: now) else { throw KeychainStore.conflict }
        var spent = policy(.once)
        spent.consumed = true
        var expired = policy(.timed)
        expired.deadline = now
        var limited = policy(.always)
        limited.program = program
        limited.folder = try canonical(".")
        limited.listed = false
        limited.delivery = .stdin
        try KeychainStore.locked {
            for (name, rule) in [("once", policy(.once)), ("spent", spent),
                                ("expired", expired), ("timed", policy(.timed)),
                                ("ask", policy(.ask)), ("private", policy(.blocked)),
                                ("empty", policy(.trusted)), ("hidden", limited)] {
                try KeychainStore.save(name, value, rule, project: project)
            }
            try KeychainStore.save("remember", value, policy(.trusted), project: project, remembering: grant)
            try KeychainStore.save("hidden", value, policy(.ask), project: .global)
        }
        let entries = try KeychainStore.inventory().entries
        let active = entries.filter { $0.hasAutomaticAccess(preferences: prefs, at: now) }
        precondition(active.count == 4 && Set(active.map(\.name)) == ["remember", "once", "timed", "hidden"])
        let saved = try KeychainStore.entry("remember", project: project)
        precondition(!saved.hasAutomaticAccess(preferences: prefs, at: now.addingTimeInterval(CommandGrant.lifetime)))
        var outdated = prefs
        outdated.revision = UUID()
        precondition(!saved.hasAutomaticAccess(preferences: outdated, at: now))
        var paused = prefs
        paused.paused = true
        precondition(!entries.contains { $0.hasAutomaticAccess(preferences: paused, at: now) })
        try expectDenial { _ = try AutomaticAccess(entries, preferences: paused) }
        let signing = Entry(name: "legacy", project: project, isLogin: false, signing: true,
                            publicKey: nil, permissions: policy(.always))
        precondition(!signing.hasAutomaticAccess(preferences: prefs))

        let request = try AutomaticAccess(entries, preferences: prefs)
        precondition(request.authorization == .mac)
        var stronger = active[0]
        stronger.permissions.reveal = .touch
        let mixed = try AutomaticAccess([stronger, active[1]], preferences: prefs)
        precondition(mixed.authorization == .touch)
        // A search result cannot stand in for the entire reviewed set.
        try expectDenial { try AutomaticAccess([saved], preferences: prefs).applyToFixture() }
        let once = try KeychainStore.entry("once", project: project)
        _ = try KeychainStore.locked { try KeychainStore.save(once.name, value, once.permissions, replacing: once) }
        try expectDenial { try request.applyToFixture() }
        try KeychainStore.checkCurrent(saved)

        let current = try KeychainStore.inventory().entries
        try AutomaticAccess(current, preferences: prefs).applyToFixture()
        let history = try KeychainStore.activity()
        for old in current {
            let new = try KeychainStore.entry(old.name, project: old.project)
            guard old.hasAutomaticAccess(preferences: prefs) else {
                precondition(old == new)
                continue
            }
            var expected = old.permissions
            if expected.use == .trusted { expected.trusted = nil }
            else { expected.use = .blocked; expected.deadline = nil }
            precondition(new.permissions == expected && new.activityID == old.activityID)
            precondition(!new.hasAutomaticAccess(preferences: prefs) && new.permissions.readGate != .allow)
            precondition((try? KeychainStore.load(new)) == nil)
            precondition(history.contains { $0.action == "Revoke Access" && $0.entryID == new.activityID })
        }
        let unchanged = try KeychainStore.preferences()
        precondition(unchanged == prefs)

        // Make one disposable item unreadable without authentication. A single
        // failure must not silently undo or skip other revocations.
        let broken = try KeychainStore.locked {
            try KeychainStore.save("other", value, limited, project: project)
            return try KeychainStore.save("broken", value, limited, project: project)
        }
        let index = try JSONEncoder().encode(broken)
        let guarded = try ProtectedValue(value, metadata: index, gate: .mac)
        let fields = [kSecAttrGeneric as String: index,
                      kSecValueData as String: try PropertyListEncoder().encode(guarded)]
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "com.rgbjoy.keydish.tests." + id,
                                    kSecAttrAccount as String: broken.id]
        guard SecItemUpdate(query as CFDictionary, fields as CFDictionary) == errSecSuccess else { throw KeychainStore.conflict }
        try expectDenial { try AutomaticAccess(KeychainStore.inventory().entries, preferences: prefs).applyToFixture() }
        try KeychainStore.checkCurrent(broken)
        let other = try KeychainStore.entry("other", project: project)
        precondition(other.permissions.use == .blocked)
        print("Automatic access filtering, owner gates, stale reviews and partial revocation checks passed.")
    }
}
#endif
