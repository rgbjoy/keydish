#if KEYDISH_TESTS
import Foundation
import AppKit
import CryptoKit
import Security
import LocalAuthentication

// Only disposable test builds link the fixture.
#if !KEYDISH_OWNER_CHECK
@main
#endif
enum Fixture {
    @MainActor static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let id = ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"], UUID(uuidString: id) != nil else { exit(1) }
        if args.first != "fixture" { Command.main(args) }
        guard args.count > 1 else { exit(1) }
        if args[1] == "clear" {
            try KeychainStore.locked {
                // The file-based Mac Keychain can delete only one match by default.
                // Clear both UUID-scoped services, including records that cannot decode.
                for suffix in ["", ".settings"] {
                    let query: [String:Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: "com.rgbjoy.keydish.tests." + id + suffix
                    ]
                    var deletion = query
                    deletion[kSecMatchLimit as String] = kSecMatchLimitAll
                    let status = SecItemDelete(deletion as CFDictionary)
                    guard status == errSecSuccess || status == errSecItemNotFound,
                          SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound else {
                        throw KeydishError("Failed to clear the disposable test service (OSStatus \(status)).")
                    }
                }
            }
            return
        }
        if args[1] == "recover" {
            try KeychainStore.recoverPaused()
            let restored = try KeychainStore.preferences()
            precondition(restored.paused && restored.generate == .deny && restored.create == .deny)
            return
        }
        if args[1] == "missing-settings" || args[1] == "malformed-settings" {
            let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
                kSecAttrAccount as String:"preferences",
                kSecAttrService as String:"com.rgbjoy.keydish.tests." + id + ".settings"]
            let invalid = [kSecValueData as String: Data("invalid".utf8)]
            let status = args[1] == "missing-settings" ? SecItemDelete(q as CFDictionary)
                : SecItemUpdate(q as CFDictionary, invalid as CFDictionary)
            guard status == errSecSuccess else { throw KeydishError("Test policy update failed (OSStatus \(status)).") }
            return
        }
        let previous = try KeychainStore.preferences()
        switch args[1] {
        #if KEYDISH_CLIPBOARD_TESTS
        case "clipboard-tests":
            try clipboardTests()
        case "entry-details-tests":
            try entryDetailsTests()
        case "activity-tests":
            try ActivityTests.run()
        #endif
        #if KEYDISH_AUTOMATIC_TESTS
        case "automatic-tests":
            try automaticTests()
        #endif
        case "recovery-tests":
            try recoveryTests()
        case "owner-repair":
            // Scope this exercise to the synthetic entry in the guided check.
            let item = try KeychainStore.entry("owner-test", project: Project.current())
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.rgbjoy.keydish.tests." + id,
                kSecAttrAccount as String: item.id
            ]
            let incomplete = [kSecAttrGeneric as String: Data("incomplete".utf8)]
            guard SecItemUpdate(query as CFDictionary, incomplete as CFDictionary) == errSecSuccess else { exit(1) }
            KeychainStore.notify()
        case "settings":
            var settings = previous
            switch args[2] {
            case "unattended":
                settings.defaults.use = .always
                settings.defaults.replace = .allow
                settings.defaults.remove = .allow
                settings.paused = false
                settings.create = .allow
            case "rotate":
                settings = Preferences()
                settings.defaults.replace = .allow
            case "defaults": settings = Preferences()
            case "no-generate": settings.generate = .deny
            case "ask-generate": settings.generate = .touch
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
            let project = try args[2] == "folder" ? Project.at(args[3]) : Project.current()
            try KeychainStore.locked { try KeychainStore.save(args[2], item, p, project: project) }
        case "remember", "expired-command":
            // Simulate the owner's choice only in the UUID-scoped test service.
            let project = try Project.current()
            let entry = try KeychainStore.entry(args[2], project: project)
            let p = entry.permissions
            precondition(p.use == .trusted)
            let command = Array(args.dropFirst(3))
            let exe = command[command.firstIndex(of: "--")! + 1]
            guard let request = try CommandGrant(program: Program(exe), folder: canonical("."), project: project,
                                                 args: command, revision: previous.revision) else { exit(1) }
            let grant = request.issued(at: args[1] == "remember" ? Date() : Date().addingTimeInterval(-900))
            // Seed a fresh synthetic value. A real guarded value cannot be opened by this test.
            let sample = try entry.isLogin ? Credential(username: "prior", value: "sample") : LocalKeys.generate(signing: false)
            try KeychainStore.locked {
                try KeychainStore.save(entry.name, sample, p, replacing: entry, remembering: grant)
            }
        case "forget":
            let entry = try KeychainStore.entry(args[2], project: Project.current())
            guard entry.permissions.trusted != nil else { exit(1) }
            let silent = LAContext()
            silent.interactionNotAllowed = true
            defer { silent.invalidate() }
            var next = entry.permissions
            next.trusted = nil
            try KeychainStore.changePermissions(entry, to: next, context: silent)
            guard (try? KeychainStore.changePermissions(entry, to: next, context: silent)) == nil else { exit(1) }
        case "inspect-guarded":
            let entry = try KeychainStore.entry(args[2], project: Project.current())
            precondition(entry.permissions.readGate != .allow)
            let silent = LAContext()
            silent.interactionNotAllowed = true
            precondition((try? KeychainStore.load(entry)) == nil)
            precondition((try? KeychainStore.load(entry, context: silent)) == nil)
        case "inspect-random":
            let entry = try KeychainStore.entry(args[2], project: Project.current())
            let secret = try KeychainStore.load(entry)
            guard !secret.signing, Data(base64Encoded: secret.value)?.count == 32 else { exit(1) }
            let all = try JSONEncoder().encode(KeychainStore.activity())
            precondition(all.range(of: Data(secret.value.utf8)) == nil)
        case "sign-policy":
            let entry = try KeychainStore.entry(args[2], project: Project.current())
            precondition(entry.signing && entry.permissions.reveal == .deny && entry.permissions.replace == .deny)
            var p = entry.permissions
            p.use = UseMode(rawValue: args[3])!
            let fresh = try LocalKeys.generate(signing: true)
            try KeychainStore.locked {
                func mustRefuse(_ action: () throws -> Void) throws {
                    do { try action() }
                    catch let error as KeydishError where error.status == 5 { return }
                    throw KeydishError("A prohibited signing key write succeeded.")
                }
                if p.use.silent {
                    try mustRefuse { try KeychainStore.save("silent-sign", fresh, p.issued(), project: entry.project) }
                }
                var safe = p
                safe.restrictToSigning()
                try mustRefuse { try KeychainStore.save(entry.name, fresh, safe, replacing: entry) }
                safe.remove = .allow
                try mustRefuse { try KeychainStore.save("silent-delete", fresh, safe, project: entry.project) }

                // Recreate the 4.0 format only in this fresh test namespace.
                // The shipping writer cannot create a legacy key anymore.
                let legacy = Entry(name: entry.name, project: entry.project, isLogin: false, signing: true,
                                   publicKey: try LocalKeys.publicKey(for: fresh), permissions: p.issued())
                let index = try JSONEncoder().encode(legacy)
                let box = try ProtectedValue(fresh, metadata: index, gate: legacy.permissions.readGate)
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: "com.rgbjoy.keydish.tests." + id,
                    kSecAttrAccount as String: entry.id
                ]
                let fields = [kSecAttrGeneric as String: index,
                              kSecValueData as String: try PropertyListEncoder().encode(box)]
                guard SecItemUpdate(query as CFDictionary, fields as CFDictionary) == errSecSuccess,
                      try KeychainStore.entry(entry.name, project: entry.project) == legacy else { exit(1) }
            }
        case "verify":
            let data = try Command.readBytes(.standardInput, limit: 4096)
            guard data.count >= 96 else { exit(1) }
            let key = try Curve25519.Signing.PublicKey(rawRepresentation: data.prefix(32))
            guard key.isValidSignature(data.dropFirst(32).prefix(64), for: data.dropFirst(96)) else { exit(1) }
        case "activity":
            let events = try KeychainStore.activity()
            precondition(events.count <= 50)
            FileHandle.standardOutput.write(try JSONEncoder().encode(events))
        case "store-check":
            let project = try Project.current()
            let prefs = try KeychainStore.preferences()
            let policy = Permissions(use: .always)
            let original = try LocalKeys.generate(signing: false)
            try KeychainStore.locked { try KeychainStore.save("initial",original,policy,project:project) }
            let current = try KeychainStore.preferences()
            precondition(!prefs.initialized && current.initialized)
            let old = try KeychainStore.entry("initial",project:project)
            let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
                kSecAttrAccount as String: old.id, kSecReturnData as String:true,
                kSecAttrService as String:"com.rgbjoy.keydish.tests." + id]
            var p: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &p)
            guard status == errSecSuccess, let data = p as? Data else { exit(1) }
            precondition(data.range(of: Data(original.value.utf8)) == nil)
            let loaded = try KeychainStore.load(old)
            precondition(loaded.value == original.value)
            let replacement = try LocalKeys.generate(signing:false)
            try KeychainStore.locked { try KeychainStore.save(old.name,replacement,policy,replacing:old) }
            precondition((try? KeychainStore.load(old)) == nil)
            precondition((try? KeychainStore.locked { try KeychainStore.remove(old) }) == nil)
            let active = try KeychainStore.entry("initial",project:project)
            try KeychainStore.locked { try KeychainStore.remove(active) }
            precondition((try? KeychainStore.recoverPaused()) == nil)
            print("Storage, initialization and stale record checks passed.")
        case "policy-tests":
            precondition(Gate.suggestion(usable: false, type: .touchID) == .mac)
            precondition(Gate.suggestion(usable: true, type: .none) == .mac)
            precondition(Gate.suggestion(usable: true, type: .touchID) == .touch)
            let now = Date()
            guard let request = try CommandGrant(program: Program("/usr/bin/true"), folder: canonical("."),
                project: Project.current(), args: ["--stdin","sample","--","/usr/bin/true","private-argument"],
                revision: previous.revision) else { exit(1) }
            let grant = request.issued(at: now, ticks: 100)
            precondition(grant.active(revision: previous.revision, at: now.addingTimeInterval(899), ticks: 101))
            precondition(!grant.active(revision: previous.revision, at: now.addingTimeInterval(900), ticks: 101))
            precondition(!grant.active(revision: previous.revision, at: now.addingTimeInterval(-1), ticks: 101))
            precondition(!grant.active(revision: previous.revision, at: now, ticks: 900_000_000_100))
            precondition(!grant.active(revision: previous.revision, at: now, ticks: 99))
            precondition(!grant.active(revision: UUID(), at: now, ticks: 101))
            let saved = try JSONEncoder().encode(grant)
            precondition(saved.range(of: Data("private-argument".utf8)) == nil)
            let legacy = try JSONSerialization.data(withJSONObject: ["path": grant.path, "digest": grant.digest.base64EncodedString()])
            let old = try JSONDecoder().decode(CommandGrant.self, from: legacy)
            precondition(!old.permits(request, at: now))
            for mode in UseMode.allCases {
                var p = Permissions(use: mode, remove: .allow).issued()
                p.restrictToSigning()
                precondition(p.use == (mode == .blocked ? .blocked : .ask) && p.remove == .deny)
                try p.validate(signing: true)
            }
            let data = Data(repeating: 42, count: 1_048_576)
            let signer = try LocalKeys.generate(signing: true)
            let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: LocalKeys.publicKey(for: signer)!)
            let signature = try LocalKeys.signature(for: data, using: signer)
            precondition(verifier.isValidSignature(signature, for: data))
            precondition(!verifier.isValidSignature(signature, for: data.dropLast()))
            precondition((try? LocalKeys.signature(for: data + Data([0]), using: signer)) == nil)
            print("Touch ID selection, remembered approval limits, signing policy and signature verification passed.")
            let words = ["café", "cafe\u{301}", "literal", "lit", "test\nline"]
            let source = Data(words.joined(separator: " ").utf8)
            let masked = Data(Array(repeating: "[REDACTED]", count: words.count).joined(separator: " ").utf8)
            for split in 0...source.count {
                var filter = OutputFilter(words)
                let first = filter.accept(source.prefix(split))
                let second = filter.accept(source.dropFirst(split), final: true)
                precondition(first + second == masked)
            }
            let scopes = [Project(root: "/alpha/demo", id: "12345678"), Project(root: "/beta/demo", id: "87654321")]
            precondition(scopes[0].activityLabel != scopes[1].activityLabel)
            precondition(scopes[0].displayPath != scopes[1].displayPath)
            for a in Gate.allCases { for b in Gate.allCases { for c in Gate.allCases {
                let ordered: [Gate] = [.deny,.touch,.mac,.allow]
                let expected = ordered.first { [a,b,c].contains($0) }
                precondition(Gate.strictest([a,b,c]) == expected)
            } } }
            for mode in UseMode.allCases {
                for channel in Delivery.allCases {
                    for share in [true, false] {
                        let p = Permissions(use: mode, approval: .touch, delivery: channel, shareUsername: share).issued()
                        for choice in 1...7 {
                            let r = Request(path:"/usr/bin/true",folder:"/",input:choice & 1 != 0,
                                            environment:choice & 2 != 0,user:choice & 4 != 0)
                            let allowsInput = !r.input || [.stdin,.both].contains(channel)
                            let allowsEnv = !r.environment || [.environment,.both].contains(channel)
                            let allowsUser = !r.user || channel == .username || (share && [.environment,.both].contains(channel))
                            let permitted = mode != .blocked && allowsInput && allowsEnv && allowsUser
                            let expected: Gate? = permitted ? ([.ask,.trusted].contains(mode) ? .touch : .allow) : nil
                            precondition((try? p.check(r)) == expected)
                        }
                    }
                }
            }
            print("Unicode masking, project labels, 64 gate combinations and 336 delivery decisions passed.")
            precondition(Gate.strictest([.allow, .mac, .touch]) == .touch)
            precondition(Gate.strictest([.touch, .deny]) == .deny)
            let sample = Request(path:"/bin/test",folder:"/work",input:true,environment:false,user:false)
            var folder = Permissions(use: .always)
            folder.folder = "/work"
            precondition((try? folder.check(sample)) == .allow)
            folder.folder = "/wor"
            precondition((try? folder.check(sample)) == nil)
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
