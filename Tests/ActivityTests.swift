#if KEYDISH_TESTS
import Foundation

enum ActivityTests {
    static func run() throws {
        let key = Entry(name: "demo", project: .global, isLogin: false, signing: false,
                        publicKey: nil, permissions: Permissions())
        let renamed = Entry(name: "new", project: Project(root: "/tmp/example", id: String(repeating: "a", count: 64)),
                            isLogin: false, signing: false, publicKey: nil, permissions: key.permissions,
                            historyID: key.activityID)
        let replacement = Entry(name: key.name, project: key.project, isLogin: false, signing: false,
                                publicKey: nil, permissions: key.permissions)
        func event(_ action: String, _ result: String, automatic: Bool? = nil) -> Activity {
            Activity(id: UUID(), date: Date(), action: action, name: key.name, project: "Global", program: "example",
                     result: result, entryID: key.activityID, automatic: automatic)
        }

        let run = event("Run", "Launched", automatic: true)
        let approved = event("Run", "Launched", automatic: false)
        let unrelated = [event("Public key", "Allowed"), event("Replace", "Allowed"), event("Run", "Blocked"),
                         event("Run", "Needs approval"), event("Sign", "Blocked"), event("Remove", "Allowed")]
        precondition(unrelated.allSatisfy { !$0.isUse && !$0.isAutomaticRun })
        precondition(approved.isUse && !approved.isAutomaticRun && run.isAutomaticRun)
        precondition(["Copy", "Reveal", "Sign"].allSatisfy { event($0, "Allowed").isUse })
        precondition(run.contains(" AutoMatic  EXAMPLE demo global  ") && !approved.contains("automatic"))
        precondition(run.contains("launched automatically"))
        precondition(!run.contains("example blocked"))
        precondition(run.matches(renamed) && !run.matches(replacement))
        let history = unrelated + [run, approved]
        precondition(Activity.lastUse(of: renamed, in: history)?.id == run.id)
        precondition(Activity.lastUse(of: replacement, in: history) == nil)

        let json = """
        {"id":"\(UUID().uuidString)","date":0,"action":"Run","name":"demo","project":"Global","program":"example","result":"Launched"}
        """
        let legacy = try JSONDecoder().decode(Activity.self, from: Data(json.utf8))
        precondition(legacy.isUse && !legacy.isAutomaticRun && !legacy.matches(key))
        precondition(Activity.lastUse(of: key, in: [legacy]) == nil)

        var changes = ActivityChanges()
        precondition(changes.receive([legacy]).isEmpty)
        precondition(changes.receive(unrelated + [legacy]).isEmpty)
        precondition(changes.receive(history).map(\.id) == [run.id, approved.id])
        precondition(changes.receive(history).isEmpty)
        precondition(changes.receive([run]).isEmpty)
        print("Verified per-key history, last use, search, automatic events and duplicate suppression.")
    }
}
#endif
