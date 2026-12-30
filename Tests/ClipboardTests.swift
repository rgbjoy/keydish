#if KEYDISH_CLIPBOARD_TESTS
import AppKit

extension Fixture {
    @MainActor static func clipboardTests() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = TimedClipboard(board: board, lifetime: .milliseconds(150))
        func rejected(_ operation: () throws -> Void) {
            let count = board.changeCount
            do { try operation(); preconditionFailure("Unexpected clipboard access") }
            catch { precondition(board.changeCount == count) }
        }

        let credential = try Credential(username: "local@example.invalid", value: "  𝄞\ndisposable 🔐\t ")
        var rules = Permissions()
        rules.use = .always
        rules.reveal = .mac
        try KeychainStore.locked { try KeychainStore.save("copy-test", credential, rules, project: .global) }
        let entry = try KeychainStore.entry("copy-test", project: .global)
        let unlocked = try VisibleValue(entry: entry, credential: KeychainStore.load(entry))
        try unlocked.copy(to: clipboard, username: false)
        precondition(board.string(forType: .string) == credential.value)
        for type in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"] {
            precondition(board.types?.contains(.init(type)) == true)
        }
        try unlocked.copy(to: clipboard, username: true)
        precondition(board.string(forType: .string) == credential.username)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        precondition(board.string(forType: .string) == nil)

        try unlocked.copy(to: clipboard, username: false)
        board.clearContents()
        precondition(board.setString("another app", forType: .string))
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        clipboard.clear()
        precondition(board.string(forType: .string) == "another app")

        rules.reveal = .deny
        try KeychainStore.locked { try KeychainStore.save(entry.name, credential, rules, replacing: entry) }
        let blocked = try KeychainStore.entry(entry.name, project: .global)
        rejected { try unlocked.copy(to: clipboard, username: false) }
        rejected { try unlocked.copy(to: clipboard, username: true) }
        rejected { _ = try VisibleValue(entry: blocked, credential: credential) }

        let privateKey = try LocalKeys.generate(signing: true)
        rules.use = .ask
        try KeychainStore.locked { try KeychainStore.save("copy-signing", privateKey, rules, project: .global) }
        let signing = try KeychainStore.entry("copy-signing", project: .global)
        rejected { _ = try VisibleValue(entry: signing, credential: privateKey) }
        rejected { _ = try VisibleValue(entry: entry, credential: privateKey) }
        try clipboard.write(KeychainStore.publicKey(signing).base64EncodedString())
        let expected = try LocalKeys.publicKey(for: privateKey)?.base64EncodedString()
        precondition(expected != privateKey.value && board.string(forType: .string) == expected)
        clipboard.clear()
        precondition(board.string(forType: .string) == nil)
        print("Private pasteboard, expiry, ownership, login, revocation and public-key checks passed")
    }
}
#endif
