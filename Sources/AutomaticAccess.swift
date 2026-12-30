import Foundation

extension Entry {
    // These are current grants. Folder, program and delivery restrictions still
    // apply when a command runs. Legacy signing policies cannot be used silently.
    func hasAutomaticAccess(preferences: Preferences, at now: Date = Date()) -> Bool {
        guard !preferences.paused, !signing else { return false }
        switch permissions.use {
        case .ask, .blocked: return false
        case .trusted: return permissions.trusted?.active(revision: preferences.revision, at: now) == true
        case .once: return !permissions.consumed
        case .timed: return permissions.deadline.map { now < $0 } ?? false
        case .always: return true
        }
    }
}

@MainActor
struct AutomaticAccess {
    private let targets: [Entry]
    private let preferences: Preferences

    init(_ entries: [Entry], preferences: Preferences) throws {
        try preferences.requireActive()
        let now = Date()
        targets = entries.filter { $0.hasAutomaticAccess(preferences: preferences, at: now) }
            .sorted { $0.id < $1.id }
        guard !targets.isEmpty else { throw denied("No automatic access is active.") }
        self.preferences = preferences
    }

    var authorization: Gate { .strictest(targets.map(\.permissions.admin)) }

    static func revokeAll(_ entries: [Entry], preferences: Preferences) async throws {
        do {
            let request = try AutomaticAccess(entries, preferences: preferences)
            let count = request.targets.count
            try await request.authorization.authorize(
                "Revoke automatic access to \(count) \(count == 1 ? "entry" : "entries") across all projects?")
            try request.apply()
        } catch {
            Activity.record("Revoke All", name: "access", project: .global, error: error)
            throw error
        }
    }

    // Each of these entries is already usable without a prompt. Never reuse
    // the owner's authorization to open an unrelated, protected credential.
    private func revoke(_ entry: Entry) throws {
        var next = entry.permissions
        next.trusted = nil
        if next.use != .trusted {
            next.use = .blocked
            next.deadline = nil
        }
        let value = try KeychainStore.load(entry)
        let saved = try KeychainStore.save(entry.name, value, next, replacing: entry)
        guard saved.revision != entry.revision, saved.permissions == next else { throw KeychainStore.conflict }
        try KeychainStore.checkCurrent(saved)
    }

    private func apply() throws {
        var revoked = [Entry]()
        defer {
            // Activity writes take the same store lock. Record only confirmed
            // changes after releasing it, including any partial success.
            for entry in revoked {
                Activity.record("Revoke Access", name: entry.name, project: entry.project, entryID: entry.activityID)
            }
            KeychainStore.notify()
        }
        try KeychainStore.locked {
            guard preferences == (try KeychainStore.preferences()) else { throw KeychainStore.conflict }
            let current = try AutomaticAccess(KeychainStore.inventory().entries, preferences: preferences)
            guard targets == current.targets else { throw KeychainStore.conflict }

            // Keychain updates are atomic per item only. Keep successful
            // revocations and try the remaining entries if one is unreadable.
            for entry in targets {
                do {
                    try revoke(entry)
                    revoked.append(entry)
                } catch { continue }
            }
            guard revoked.count == targets.count else {
                throw denied("Confirmed \(revoked.count) of \(targets.count) revocations. Review the remaining entries or pause access.")
            }
        }
    }

    #if KEYDISH_TESTS && KEYDISH_AUTOMATIC_TESTS
    func applyToFixture() throws { try apply() }
    #endif
}
