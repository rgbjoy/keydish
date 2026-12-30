#if KEYDISH_TESTS
import Foundation
import AppKit
import Security

// Linked only into the disposable CLI test executable, under a unique service.
@main enum Fixture {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let id = ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"], UUID(uuidString: id) != nil else { exit(1) }
        if args.first != "fixture" { Command.main(args) }
        let previous = try KeychainStore.preferences()
        switch args[1] {
        case "clear":
            try KeychainStore.locked {
                for entry in try KeychainStore.entries() { try KeychainStore.remove(entry) }
                let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
                    kSecAttrService as String:"com.rgbjoy.keydish.tests." + id + ".settings",
                    kSecAttrAccount as String:"preferences"]
                let status = SecItemDelete(q as CFDictionary)
                precondition(status == errSecSuccess || status == errSecItemNotFound)
            }
        case "settings":
            var settings = previous
            switch args[2] {
            case "unattended":
                settings.defaults.use = .always
                settings.defaults.replace = .allow
                settings.defaults.remove = .allow
                settings.paused = false
                settings.create = .allow
            case "paused": settings.paused = true
            case "ask": settings.defaults.use = .ask
            case "no-create": settings.create = .deny
            case "ask-create": settings.create = .mac
            default: exit(1)
            }
            try KeychainStore.configure(settings, from: previous)
        case "seed":
            var p = Permissions()
            p.use = .always
            switch args[2] {
            case "expired": p.use = .timed; p.deadline = Date(timeIntervalSince1970: 1)
            case "one": p.use = .once
            case "touch": p.use = .ask; p.approval = .touch
            case "mac": p.use = .ask; p.approval = .mac; p.replace = .mac; p.remove = .mac
            case "private": p.use = .blocked
            case "unlisted": p.listed = false
            case "stdin": p.delivery = .stdin
            case "environment": p.delivery = .environment
            case "useronly": p.delivery = .username
            case "nouser": p.shareUsername = false
            case "program": p.program = try Program(args[3])
            case "folder": p.folder = try canonical(args[3])
            default: exit(1)
            }
            let item = try Credential(username:"test.user", value:"temporary-test-value")
            try KeychainStore.locked { try KeychainStore.save(args[2], item, p) }
        case "policy-tests":
            precondition(Gate.strictest([.allow, .mac, .touch]) == .touch)
            precondition(Gate.strictest([.touch, .deny]) == .deny)
            let sample = Request(path:"/bin/test",folder:"/work",input:true,environment:false,user:false)
            let date = Date(timeIntervalSince1970: 9)
            for duration in [5,15,60,480,1440] {
                var p = Permissions()
                p.use = .timed
                p.minutes = duration
                p = p.issued(at: date)
                let end = date.addingTimeInterval(Double(duration * 60))
                precondition((try? p.check(sample, at: end.addingTimeInterval(-1))) == .allow)
                precondition((try? p.check(sample, at: end)) == nil)
                p.deadline = nil
                precondition((try? p.check(sample, at: date)) == nil)
            }
            var invalid = Permissions()
            invalid.approval = .allow
            precondition((try? invalid.validate()) == nil)
            invalid = Permissions()
            invalid.reveal = .allow
            precondition((try? invalid.validate()) == nil)
            var asked = false
            for response in [NSApplication.ModalResponse.alertFirstButtonReturn, .abort, .cancel] {
                do {
                    try Approval.requireConsent(response) { asked = true; return true }
                    fatalError("Non-approval accepted")
                } catch let problem as KeydishError { precondition(problem.status == 5 && !asked) }
            }
            do {
                try Approval.requireConsent(.alertSecondButtonReturn) { false }
                fatalError("Accepted without authentication")
            } catch let problem as KeydishError { precondition(problem.status == 5) }
            try Approval.requireConsent(.alertSecondButtonReturn) { true }
            print("Policy validation, expiry and approval decision checks passed.")
        default: exit(1)
        }
    }
}
#endif
