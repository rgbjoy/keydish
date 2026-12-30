import AppKit
import LocalAuthentication

enum Approval {
    static func requireConsent(_ decision: NSApplication.ModalResponse, authenticate: () -> Bool) throws {
        guard decision == .alertSecondButtonReturn else { throw denied("Request denied or timed out.") }
        guard authenticate() else { throw denied("Approval failed or was cancelled.") }
    }

    // Keep the evaluated context for this operation's Secure Enclave access only.
    struct Consent {
        let remember: Bool
        let context: LAContext?
    }
    @discardableResult
    @MainActor static func request(_ gate: Gate, action: String, detail: String, interactive: Bool,
                        mayRemember: Bool = false) throws -> Consent {
        switch gate {
        case .allow: return Consent(remember: false, context: nil)
        case .deny: throw denied("The Mac app blocks this operation.")
        case .mac, .touch: break
        }
        guard interactive else { throw KeydishError("Approval required (\(gate.label)).", status: 6) }
        guard detail.utf8.count <= 8192 else { throw denied("Request is too long to review.") }
        let context = try gate.context()
        var approved = false
        defer { if !approved { context.invalidate() } }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate()
        let alert = NSAlert()
        alert.messageText = action
        alert.informativeText = mayRemember
            ? "Remembering allows this parent process to repeat the exact request for 15 minutes without unlocking again. Programs can save or send secrets. Check scripts and project files before approving."
            : "Review this request. Programs receiving a credential can save or send it."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 175))
        let details = NSTextView(frame: scroll.bounds)
        details.isEditable = false
        details.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        details.string = detail
        details.isVerticallyResizable = true
        details.textContainer?.widthTracksTextView = true
        scroll.documentView = details
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Deny").keyEquivalent = "\r"
        alert.addButton(withTitle: "Approve Once…").keyEquivalent = ""
        if mayRemember { alert.addButton(withTitle: "Remember & Run…").keyEquivalent = "" }
        let timer = Timer(timeInterval: 90, repeats: false) { _ in
            MainActor.assumeIsolated { NSApplication.shared.abortModal() }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        let decision = alert.runModal()
        timer.invalidate()
        let remember = mayRemember && decision == .alertThirdButtonReturn
        try requireConsent(remember ? .alertSecondButtonReturn : decision) {
            let completed = DispatchSemaphore(value: 0)
            final class Answer: @unchecked Sendable { var granted = false }
            let answer = Answer()
            context.evaluatePolicy(gate.policy, localizedReason: remember ? "Remember this command for 15 minutes? " + action : action) { ok, _ in
                answer.granted = ok
                completed.signal()
            }
            return completed.wait(timeout: .now() + 60) == .success && answer.granted
        }
        approved = true
        return Consent(remember: remember, context: context)
    }
}
