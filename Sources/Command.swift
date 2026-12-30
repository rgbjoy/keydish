import Foundation
import Security

enum Command {
    static let usage = """
    Keydish  ·  Local secrets for your projects. Works offline.

      keydish generate NAME [--signing] [--access MODE]
      keydish add NAME --stdin [--user-file PATH] [--access MODE]
      keydish run --stdin NAME -- COMMAND [ARGS...]
      keydish run --env VAR=NAME [--user USER_VAR=NAME] -- COMMAND [ARGS...]
      keydish check [same options as run]
      keydish sign NAME --stdin
      keydish public-key NAME
      keydish replace NAME --stdin [--user-file PATH]
      keydish remove NAME --confirm
      keydish list | has NAME | permissions NAME | doctor

    Uses the nearest Git project or this folder. Put --global before a command
    for shared entries. No automatic fallback. Use --no-prompt for automation.
    Generate creates a 32-byte random secret or a signing-only Ed25519 key.
    Sign reads up to 1 MiB. Public keys and signatures are Base64.
    Run gives the program the credential with minimal environment and explicit input.
    Check previews without spending a use. Replace forgets the approved command.
    Remembered commands last up to 15 minutes in one parent process.
    Signing requires a fresh owner approval for every message.
    Use --access ask or blocked to narrow a default. Unattended defaults also
    allow once, 5m, 15m, 1h, 8h or 24h. Use nonsecret names, never secret arguments.
    Exit 4 = absent, 5 = denied, 6 = approval needed. Run returns the child status.
    """

    static func readBytes(_ input: FileHandle, limit: Int) throws -> Data {
        guard isatty(input.fileDescriptor) == 0 else {
            throw KeydishError("Redirect input from a private source.")
        }
        var data = Data()
        while data.count <= limit {
            guard let next = try input.read(upToCount: limit + 1 - data.count), !next.isEmpty else { break }
            data.append(next)
        }
        guard data.count <= limit else { throw KeydishError("Input exceeds the size limit.") }
        return data
    }

    static func read(_ input: FileHandle, limit: Int = 12 * 1024) throws -> String {
        let data = try readBytes(input, limit: limit)
        guard let text = String(data: data, encoding: .utf8) else {
            throw KeydishError("Input must be UTF-8 up to \(limit) bytes.")
        }
        return text
    }

    @MainActor static func execute(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var interactive = true
        var global = false
        while let option = args.first, option == "--global" || option == "--no-prompt" {
            if option == "--global" { global = true } else { interactive = false }
            args.removeFirst()
        }
        if let verb = args.first, ["--help", "-h", "help"].contains(verb) { print(usage); return 0 }
        let project = try global ? Project.global : Project.current()
        switch args.first {
        case "doctor" where args.count == 1:
            let prefs = try KeychainStore.preferences()
            let inventory = try KeychainStore.inventory()
            print("Keychain metadata available")
            if !inventory.damaged.isEmpty { print("Some entries need attention in the Mac app.") }
            print((try? Gate.touch.context()) != nil ? "Touch ID available" : "Touch ID unavailable")
            print("Scope: \(String(reflecting: project.description))")
            print(prefs.paused ? "Command access paused" : "New entries: \(prefs.rules(for: project, signing: false).use.label)")
        case "list" where args.count == 1:
            try KeychainStore.preferences().requireActive()
            for item in try KeychainStore.inventory().entries where item.project == project && item.permissions.discoverable {
                print("\(item.name)\t\(item.kind.lowercased())")
            }
        case "has", "permissions":
            guard args.count == 2 else { throw KeydishError("Specify one entry name.", status: 2) }
            let prefs = try KeychainStore.preferences()
            try prefs.requireActive()
            let entry = try KeychainStore.entry(args[1], project: project, forAgent: true)
            let p = entry.permissions
            if args[0] == "has" { print("present"); return 0 }
            let now = Date()
            print("Use: \(p.state(at: now, revision: prefs.revision, signing: entry.signing))")
            if p.use == .ask || p.use == .trusted { print("Approval: \(p.approval.label)") }
            print("Delivery: \(entry.signing ? "Sign only" : p.delivery.label)")
            if p.use == .trusted {
                if let grant = p.trusted, grant.active(revision: prefs.revision, at: now),
                   let scope = grant.scope, let expires = grant.expires {
                    print("One command remembered until \(expires.formatted(date: .omitted, time: .standard)).")
                    print("Same parent process: \(CommandParent() == scope.parent ? "yes" : "no")")
                } else { print("No command remembered") }
            }
            print("Program: \(p.program == nil ? "any" : "restricted")")
            print("Folder: \(p.folder == nil ? "any" : "restricted")")
            print("Replace: \(p.replace.label)\nRemove: \(p.remove.label)")
        case "generate", "add", "replace":
            guard args.count > 1 else { throw KeydishError("Specify an entry name.", status: 2) }
            try KeychainStore.validate(args[1])
            try Activity.track(args[0].capitalized, name: args[1], project: project) {
                try write(args, project: project, interactive: interactive)
            }
        case "sign" where args.count == 3 && args[2] == "--stdin",
             "public-key" where args.count == 2:
            try KeychainStore.validate(args[1])
            try Activity.track(args[0] == "sign" ? "Sign" : "Public key", name: args[1], project: project) {
                try LocalKeys.perform(args[1], project: project, sign: args[0] == "sign", interactive: interactive)
            }
        case "remove" where args.count == 3 && args[2] == "--confirm":
            try KeychainStore.validate(args[1])
            try Activity.track("Remove", name: args[1], project: project) {
                let prefs = try KeychainStore.preferences()
                try prefs.requireActive()
                let entry = try KeychainStore.entry(args[1], project: project, forAgent: true)
                let removal = entry.signing ? Gate.strictest([entry.permissions.remove, entry.permissions.admin]) : entry.permissions.remove
                let consent = try Approval.request(removal, action: "Remove \(entry.name) from Keydish?",
                                     detail: "Project  " + String(reflecting: project.description), interactive: interactive)
                defer { consent.context?.invalidate() }
                try KeychainStore.locked {
                    try project.recheck()
                    guard prefs == (try KeychainStore.preferences()) else { throw KeychainStore.conflict }
                    try KeychainStore.remove(entry)
                }
                KeychainStore.notify()
                return entry.activityID
            }
        case "run", "check":
            return try Invocation(Array(args.dropFirst()), project: project).run(interactive: interactive, checkOnly: args.first == "check")
        default: throw KeydishError("Invalid arguments. See keydish --help.", status: 2)
        }
        return 0
    }

    @MainActor private static func write(_ args: [String], project: Project, interactive: Bool) throws -> UUID {
        let name = args[1], replacing = args[0] == "replace", generating = args[0] == "generate"
        let signing = generating && args.count > 2 && args[2] == "--signing"
        let start = generating && !signing ? 2 : 3
        guard args.count >= start, (args.count - start) % 2 == 0, generating || args[2] == "--stdin" else {
            throw KeydishError("Use generate NAME, or add or replace NAME --stdin.")
        }
        let prefs = try KeychainStore.preferences()
        try prefs.requireActive()
        let prior = replacing ? try KeychainStore.entry(name, project: project, forAgent: true) : nil
        guard prior?.signing != true else { throw denied("Signing keys cannot be replaced.") }
        let gate = prior?.permissions.replace ?? (generating ? prefs.generate : prefs.create)
        guard gate != .deny else { throw denied("The Mac app blocks this operation.") }
        var policy = prior?.permissions ?? prefs.rules(for: project, signing: signing)
        var filePath: String?
        var explicit = false
        for i in stride(from: start, to: args.count, by: 2) {
            let option = args[i], argument = args[i+1]
            if option == "--user-file", !generating, filePath == nil { filePath = argument }
            else if option == "--access", !replacing, !explicit {
                explicit = true
                if argument == "blocked" { policy.use = .blocked }
                else if argument == "ask" && [.trusted, .ask].contains(policy.use) { policy.use = .ask }
                else if policy.use != .always { throw denied("New entries must follow the Mac app defaults.") }
                else if argument == "ask" { policy.use = .ask }
                else if argument == "once" { policy.use = .once }
                else if let minutes = ["5m":5, "15m":15, "1h":60, "8h":480, "24h":1440][argument] {
                    policy.use = .timed
                    policy.minutes = minutes
                } else { throw KeydishError("Unknown access mode.", status: 2) }
            } else { throw KeydishError("Unknown or duplicate write option.", status: 2) }
        }
        let secret = generating ? nil : try read(.standardInput)
        var username: String?
        if let filePath {
            guard let file = FileHandle(forReadingAtPath: filePath) else { throw KeydishError("Could not open the username file.") }
            defer { try? file.close() }
            username = try read(file, limit: 512)
        }
        let action = replacing ? "Replace" : generating ? "Generate" : "Add"
        let keepUsername = prior?.isLogin == true && username == nil
        let required = keepUsername ? Gate.strictest([gate, policy.readGate]) : gate
        let consent = try Approval.request(required, action: "\(action) \(name)?",
                             detail: "\(signing ? "Signing key" : "Local command") · \(policy.use.label)\nProject  " + String(reflecting: project.description),
                             interactive: interactive)
        defer { consent.context?.invalidate() }
        let saved = try KeychainStore.locked {
            try project.recheck()
            guard prefs == (try KeychainStore.preferences()) else { throw KeychainStore.conflict }
            if let prior, keepUsername { username = try KeychainStore.load(prior, context: consent.context).username }
            let item = try secret.map { try Credential(username: username, value: $0) } ?? LocalKeys.generate(signing: signing)
            return try KeychainStore.save(name, item, replacing ? policy : policy.issued(), replacing: prior, project: project)
        }
        KeychainStore.notify()
        if prior?.permissions.trusted != nil { print("Replaced. The next command requires approval.") }
        else { print(replacing ? "Replaced." : generating ? "Generated \(name)." : "Saved.") }
        return saved.activityID
    }

    @MainActor static func main(_ arguments: [String]) -> Never {
        do {
            // Fail closed for locked keychains or unexpected app identity changes.
            guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                throw KeydishError("Could not disable interactive Keychain prompts.")
            }
            exit(try execute(arguments))
        } catch {
            let problem = (error as? KeydishError) ?? KeydishError("Input or Keychain operation failed.")
            try? FileHandle.standardError.write(contentsOf: Data("keydish: \(problem.message)\n".utf8))
            exit(problem.status)
        }
    }
}
