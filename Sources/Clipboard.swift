import AppKit

/// Keep only an ownership token until expiry. Never read another app's pasteboard contents.
@MainActor
final class TimedClipboard {
    private let board: NSPasteboard
    private let lifetime: Duration
    private var change: Int?
    private var expiry: Task<Void, Never>?

    init(board: NSPasteboard, lifetime: Duration = .seconds(15)) {
        self.board = board
        self.lifetime = lifetime
    }

    func write(_ text: String) throws {
        let item = NSPasteboardItem()
        let failure = KeydishError("Could not copy to the clipboard.")
        guard item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setString(text, forType: .string) else { throw failure }
        expiry?.cancel()
        let count = board.prepareForNewContents(with: [.currentHostOnly])
        change = count
        guard board.writeObjects([item]), board.changeCount == count else {
            clear()
            throw failure
        }
        expiry = Task { [weak self, lifetime] in
            do { try await Task.sleep(for: lifetime) } catch { return }
            guard self?.change == count else { return }
            self?.clear()
        }
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        if let change, board.changeCount == change { board.clearContents() }
        change = nil
    }
}

struct VisibleValue {
    let entry: Entry
    let credential: Credential
    let expires = ContinuousClock.now + .seconds(15)

    init(entry: Entry, credential: Credential) throws {
        guard !entry.signing, !credential.signing, [.touch, .mac].contains(entry.permissions.revealGate),
              entry.isLogin == (credential.username != nil) else { throw KeychainStore.conflict }
        self.entry = entry
        self.credential = credential
    }

    // Recheck the sealed record as well as the row. A change notification
    // from another process may still be in transit when the user clicks.
    @MainActor
    func copy(to clipboard: TimedClipboard, username: Bool) throws {
        guard let text = username ? credential.username : credential.value else { throw KeychainStore.conflict }
        try KeychainStore.locked {
            try KeychainStore.checkCurrent(entry)
            guard ContinuousClock.now < expires else { throw denied("The value is hidden again. Try copying again.") }
            try clipboard.write(text)
        }
    }
}
