import Foundation

// History is informational. It never receives the command line, environment,
// raw input, error details, credential, signature or program output.
struct Activity: Codable, Identifiable {
    let id: UUID
    let date: Date
    let action: String
    let name: String
    let project: String
    let program: String
    let result: String
    // Optional so existing history can still be read. Use the entry's stable
    // identity across a rename or move, never its Keychain account or path.
    let entryID: UUID?
    let automatic: Bool?

    var isUse: Bool {
        switch (action, result) {
        case ("Run", "Launched"), ("Sign", "Allowed"), ("Copy", "Allowed"), ("Reveal", "Allowed"): true
        default: false
        }
    }

    var isAutomaticRun: Bool { action == "Run" && result == "Launched" && automatic == true }
    var resultLabel: String { isAutomaticRun ? "Launched automatically" : result }

    private static func label(_ text: String) -> String {
        String(text.unicodeScalars.prefix(80).filter { !CharacterSet.controlCharacters.contains($0) }
            .map(Character.init))
    }

    func matches(_ entry: Entry) -> Bool {
        if let entryID { return entryID == entry.activityID }
        // An unsuccessful command may have failed before resolving its entry.
        // Never attribute a prior owner's successful use to a reused name.
        return (result == "Blocked" || result == "Needs approval") &&
            ["Run", "Sign", "Public key", "Replace", "Remove"].contains(action) &&
            name == entry.name && project == Self.label(entry.project.activityLabel)
    }

    static func lastUse(of entry: Entry, in events: [Activity]) -> Activity? {
        events.first { $0.isUse && $0.entryID == entry.activityID }
    }

    func contains(_ query: String) -> Bool {
        let fields = [action, name, project, program, resultLabel]
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedCaseInsensitiveContains(String(word)) }
        }
    }

    static let changed = Notification.Name(KeychainStore.changed.rawValue + ".activity")
    @discardableResult static func record(_ action: String, name: String, project: Project, program: String = "Keydish",
                       entryID: UUID? = nil, automatic: Bool? = nil, error: Error? = nil) -> Bool {
        guard KeychainStore.isValid(name) else { return false }
        let status = (error as? KeydishError)?.status
        let result = error == nil ? (action == "Run" ? "Launched" : "Allowed") : status == 6 ? "Needs approval" : "Blocked"
        let event = Activity(id: UUID(), date: Date(), action: action, name: name,
                             project: label(project.activityLabel), program: label(program), result: result,
                             entryID: entryID, automatic: automatic)
        do {
            try KeychainStore.record(event)
            DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil,
                                                                          deliverImmediately: true)
            return true
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Keydish could not save recent activity.\n".utf8))
            DistributedNotificationCenter.default().postNotificationName(failed, object: nil, userInfo: nil, deliverImmediately: true)
            return false
        }
    }

    static let failed = Notification.Name(changed.rawValue + ".failed")

    static func track(_ action: String, name: String, project: Project, _ operation: () throws -> UUID) throws {
        do {
            let id = try operation()
            record(action, name: name, project: project, entryID: id)
        } catch {
            record(action, name: name, project: project, error: error)
            throw error
        }
    }
}

// Distributed notifications are only a signal to reread the local history.
// Neither the initial snapshot nor duplicate notifications indicate new uses.
struct ActivityChanges {
    private var previous: Set<UUID>?

    mutating func receive(_ history: [Activity]) -> [Activity] {
        defer { previous = Set(history.map(\.id)) }
        guard let previous else { return [] }
        return history.filter { $0.isUse && !previous.contains($0.id) }
    }
}
