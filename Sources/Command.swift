import Foundation
import Security

enum Command {
    static let usage = """
    Agent Vault  ·  Local macOS Keychain

      agent-vault                                 Open the Mac app
      agent-vault list                            Names and types only
      agent-vault has NAME                        Exit 0 if present, 4 if absent
      agent-vault permissions NAME                Show access rules only
      agent-vault add NAME --stdin [--user-file PATH] [--access MODE]
      agent-vault replace NAME --stdin [--user-file PATH]
      agent-vault remove NAME --confirm
      agent-vault run --stdin NAME -- COMMAND [ARGS...]
      agent-vault run --env VAR=NAME [--user USER_VAR=NAME] -- COMMAND [ARGS...]
      agent-vault check [same options as run]     Check without launching or spending a use
      agent-vault doctor

    Combine input options for a single trusted command. Prefer --stdin when supported.
    Set permissions in the Mac app. An unattended default can be narrowed on add
    to blocked, ask, once, 5m, 15m, 1h, 8h or 24h. Existing grants cannot be reset here.
    Put --no-prompt before a command to decline interactive approval.
    Exit 4 = absent, 5 = denied, 6 = approval needed. Run returns the child status.
    Use nonsecret names. Input is exact UTF-8 including newlines, up to 12 KiB.
    Replace keeps the existing username unless you supply a new one.
    """

    static func read(_ input: FileHandle, limit: Int = 12 * 1024) throws -> String {
        guard isatty(input.fileDescriptor) == 0 else {
            throw VaultError("Use the Mac app to enter a secret or redirect from a private source.")
        }
        var data = Data()
        while data.count <= limit {
            guard let next = try input.read(upToCount: limit + 1 - data.count), !next.isEmpty else { break }
            data.append(next)
        }
        guard data.count <= limit, let text = String(data: data, encoding: .utf8) else {
            throw VaultError("Input must be UTF-8 up to \(limit) bytes.")
        }
        return text
    }

    static func execute(_ arguments: [String]) throws -> Int32 {
        let interactive = arguments.first != "--no-prompt"
        let args = interactive ? arguments : Array(arguments.dropFirst())
        switch args.first {
        case "--help", "-h", "help": print(usage)
        case "doctor" where args.count == 1:
            let prefs = try Vault.preferences()
            _ = try Vault.entries()
            print("Keychain metadata available")
            print((try? Gate.touch.context()) != nil ? "Touch ID available" : "Touch ID unavailable")
            print(prefs.paused ? "Agent access paused" : "New entries: \(prefs.defaults.use.label)")
        case "list" where args.count == 1:
            try Vault.preferences().requireActive()
            for item in try Vault.entries() where item.permissions.discoverable {
                print("\(item.name)\t\(item.kind.lowercased())")
            }
        case "has", "permissions":
            guard args.count == 2 else { throw VaultError("Specify one entry name.", status: 2) }
            try Vault.preferences().requireActive()
            let p = try Vault.entry(args[1], forAgent: true).permissions
            if args[0] == "has" { print("present"); return 0 }
            print("Use: \(p.state(at: Date()))")
            if p.use == .ask { print("Approval: \(p.approval.label)") }
            print("Delivery: \(p.delivery.label)")
            print("Program: \(p.program == nil ? "any" : "restricted")")
            print("Folder: \(p.folder == nil ? "any" : "restricted")")
            print("Replace: \(p.replace.label)\nRemove: \(p.remove.label)")
        case "add", "replace":
            try write(args, interactive: interactive)
        case "remove" where args.count == 3 && args[2] == "--confirm":
            let prefs = try Vault.preferences()
            try prefs.requireActive()
            let entry = try Vault.entry(args[1], forAgent: true)
            try Approval.request(entry.permissions.remove, action: "Remove \(entry.name) from Agent Vault?",
                                 detail: "A local command requested permanent deletion.", interactive: interactive)
            try Vault.locked {
                guard prefs == (try Vault.preferences()) else { throw Vault.conflict }
                try Vault.remove(entry)
            }
            Vault.notify()
            print("Removed.")
        case "run", "check":
            return try Invocation(Array(args.dropFirst())).run(interactive: interactive, checkOnly: args.first == "check")
        default: throw VaultError("Invalid arguments. See agent-vault --help.", status: 2)
        }
        return 0
    }

    private static func write(_ args: [String], interactive: Bool) throws {
        guard args.count >= 3, args.count % 2 == 1, args[2] == "--stdin" else {
            throw VaultError("Use add or replace with NAME --stdin and optionally --user-file PATH.")
        }
        let name = args[1], replacing = args[0] == "replace"
        try Vault.validate(name)
        let prefs = try Vault.preferences()
        try prefs.requireActive()
        let prior = replacing ? try Vault.entry(name, forAgent: true) : nil
        let gate = prior?.permissions.replace ?? prefs.create
        guard gate != .deny else { throw denied("The Mac app blocks this operation.") }
        var policy = prior?.permissions ?? prefs.defaults
        var filePath: String?
        var explicit = false
        for i in stride(from: 3, to: args.count, by: 2) {
            let option = args[i], argument = args[i+1]
            if option == "--user-file", filePath == nil { filePath = argument }
            else if option == "--access", !replacing, !explicit {
                explicit = true
                if argument == "blocked" { policy.use = .blocked }
                else if policy.use != .always { throw denied("New entries must follow the Mac app defaults.") }
                else if argument == "ask" { policy.use = .ask }
                else if argument == "once" { policy.use = .once }
                else if let minutes = ["5m":5, "15m":15, "1h":60, "8h":480, "24h":1440][argument] {
                    policy.use = .timed
                    policy.minutes = minutes
                } else { throw VaultError("Unknown access mode.", status: 2) }
            } else { throw VaultError("Unknown or duplicate write option.", status: 2) }
        }
        let secret = try read(.standardInput)
        var username: String?
        if let filePath {
            guard let file = FileHandle(forReadingAtPath: filePath) else { throw VaultError("Could not open the username file.") }
            defer { try? file.close() }
            username = try read(file, limit: 512)
        }
        try Approval.request(gate, action: replacing ? "Replace \(name)?" : "Add \(name)?",
                             detail: "Local command · \(policy.use.label)\nFolder  " + String(reflecting: try canonical(".")),
                             interactive: interactive)
        try Vault.locked {
            guard prefs == (try Vault.preferences()) else { throw Vault.conflict }
            if let prior, username == nil { username = try Vault.load(prior).username }
            let item = try Credential(username: username, value: secret)
            try Vault.save(name, item, replacing ? policy : policy.issued(), replacing: prior)
        }
        Vault.notify()
        print(replacing ? "Replaced." : "Saved.")
    }

    static func main(_ arguments: [String]) -> Never {
        do {
            // Fail closed for locked keychains or unexpected app identity changes.
            guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                throw VaultError("Could not disable interactive Keychain prompts.")
            }
            exit(try execute(arguments))
        } catch {
            let problem = (error as? VaultError) ?? VaultError("Input or Keychain operation failed.")
            try? FileHandle.standardError.write(contentsOf: Data("agent-vault: \(problem.message)\n".utf8))
            exit(problem.status)
        }
    }
}
