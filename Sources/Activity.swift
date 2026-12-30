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

    static let changed = Notification.Name(KeychainStore.changed.rawValue + ".activity")
    @discardableResult static func record(_ action: String, name: String, project: Project, program: String = "Keydish",
                       error: Error? = nil) -> Bool {
        guard KeychainStore.isValid(name) else { return false }
        let status = (error as? KeydishError)?.status
        let result = error == nil ? (action == "Run" ? "Launched" : "Allowed") : status == 6 ? "Needs approval" : "Blocked"
        func label(_ text: String) -> String {
            String(text.unicodeScalars.prefix(80).filter { !CharacterSet.controlCharacters.contains($0) }
                .map(Character.init))
        }
        let event = Activity(id: UUID(), date: Date(), action: action, name: name,
                             project: label(project.activityLabel), program: label(program), result: result)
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

    static func track(_ action: String, name: String, project: Project, _ operation: () throws -> Void) throws {
        do {
            try operation()
            record(action, name: name, project: project)
        } catch {
            record(action, name: name, project: project, error: error)
            throw error
        }
    }
}
