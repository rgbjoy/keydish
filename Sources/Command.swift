import Foundation
import Security

enum Command {
    static let usage = """
    Agent Vault  ·  Local macOS Keychain

      agent-vault                                 Open the Mac app
      agent-vault list                            Names and types only
      agent-vault has NAME                        Exit 0 if present, 4 if absent
      agent-vault add NAME --stdin [--user-file PATH]
      agent-vault replace NAME --stdin [--user-file PATH]
      agent-vault remove NAME --confirm
      agent-vault run --stdin NAME -- COMMAND [ARGS...]
      agent-vault run --env VAR=NAME [--user USER_VAR=NAME] -- COMMAND [ARGS...]
      agent-vault doctor

    Combine input options for a single trusted command. Prefer --stdin when supported.
    The Mac app requires Touch ID to reveal values. Commands run unattended as you.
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

    private static func notifyChange() {
        DistributedNotificationCenter.default().postNotificationName(
            .init("com.rgbjoy.agent-vault.changed"), object: nil, userInfo: nil, deliverImmediately: true)
    }

    static func execute(_ args: [String]) throws -> Int32 {
        switch args.first {
        case "--help", "-h", "help":
            print(usage)
        case "doctor" where args.count == 1:
            _ = try Vault.entries()
            print("Keychain metadata available")
            print((try? Fingerprint.context()) != nil ? "Touch ID available" : "Touch ID unavailable")
        case "list" where args.count == 1:
            for item in try Vault.entries() { print("\(item.name)\t\(item.kind.lowercased())") }
        case "has" where args.count == 2:
            let present = try Vault.has(args[1])
            print(present ? "present" : "missing")
            return present ? 0 : 4
        case "add", "replace":
            guard (args.count == 3 || (args.count == 5 && args[3] == "--user-file")), args[2] == "--stdin" else {
                throw VaultError("Use add or replace with NAME --stdin and optionally --user-file PATH.")
            }
            let name = args[1], replacing = args[0] == "replace"
            try Vault.validate(name)
            var username: String?
            if args.count == 5 {
                guard let file = FileHandle(forReadingAtPath: args[4]) else { throw VaultError("Could not open the username file.") }
                defer { try? file.close() }
                username = try read(file, limit: 512)
            } else if replacing {
                username = try Vault.load(name).username
            }
            let item = try Credential(username: username, value: read(.standardInput))
            try Vault.save(name, item, replacing: replacing)
            notifyChange()
            print(replacing ? "Replaced." : "Saved.")
        case "remove" where args.count == 3 && args[2] == "--confirm":
            try Vault.remove(args[1])
            notifyChange()
            print("Removed.")
        case "run":
            return try Invocation(Array(args.dropFirst())).run()
        default:
            throw VaultError("Invalid arguments. See agent-vault --help.", status: 2)
        }
        return 0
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
