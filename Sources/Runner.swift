import Foundation
import Darwin

// Keep a partial match across pipe reads. This covers accidental literal output,
// not transformed data or a deliberately untrusted program.
struct OutputFilter {
    private let patterns: [Data]
    private let overlap: Int
    private var pending = Data()
    init(_ values: [String]) {
        patterns = Set(values.filter { !$0.isEmpty }).map { Data($0.utf8) }.sorted { $0.count > $1.count }
        overlap = max(0, (patterns.first?.count ?? 1) - 1)
    }

    mutating func accept(_ data: Data, final: Bool = false) -> Data {
        pending.append(data)
        let limit = final ? pending.endIndex : pending.endIndex - overlap
        guard pending.startIndex < limit else { return Data() }
        var cursor = pending.startIndex
        var output = Data()
        while cursor < limit {
            var first: Range<Int>?
            for pattern in patterns {
                let upper = min(pending.endIndex, (first?.lowerBound ?? limit) + pattern.count - 1)
                if upper - cursor < pattern.count { continue }
                if let match = pending.range(of: pattern, in: cursor..<upper) {
                    first = match
                    if match.lowerBound == cursor { break }
                }
            }
            guard let match = first else {
                output.append(pending[cursor..<limit])
                cursor = limit
                break
            }
            output.append(pending[cursor..<match.lowerBound])
            output.append(contentsOf: "[REDACTED]".utf8)
            cursor = match.upperBound
        }
        pending = Data(pending[cursor...])
        return output
    }
}

struct Invocation {
    struct Binding {
        let variable: String
        let name: String
        let username: Bool
    }
    var input: String?
    var bindings: [Binding] = []
    let command: [String]

    init(_ args: [String]) throws {
        let usage = VaultError("Use run with --stdin NAME, --env VAR=NAME or --user VAR=NAME, then -- COMMAND [ARGS].")
        guard let split = args.firstIndex(of: "--"), split > 0, split % 2 == 0, split + 1 < args.count else { throw usage }
        command = Array(args[(split+1)...])
        for index in stride(from: 0, to: split, by: 2) {
            let option = args[index], source = args[index+1]
            if option == "--stdin" && input == nil {
                try Vault.validate(source)
                input = source
            } else if option == "--env" || option == "--user" {
                let fields = source.split(separator: "=", maxSplits: 1)
                guard fields.count == 2 else { throw usage }
                let key = String(fields[0]), name = String(fields[1])
                guard key.wholeMatch(of: /[A-Za-z_][A-Za-z_0-9]*/) != nil,
                      !bindings.contains(where: { $0.variable == key }) else {
                    throw VaultError("Use a valid environment variable name only once per command.")
                }
                try Vault.validate(name)
                bindings.append(Binding(variable: key, name: name, username: option == "--user"))
            } else { throw usage }
        }
    }

    // Resolve executables before applying the new environment. No implicit shell.
    private func executable() throws -> URL {
        let name = command[0]
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":")
        let choices = name.contains("/") ? [name] : paths.filter { $0.hasPrefix("/") }.map { "\($0)/\(name)" }
        for path in choices where FileManager.default.isExecutableFile(atPath: path) {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue {
                return URL(fileURLWithPath: path)
            }
        }
        throw VaultError("Command not found or not executable.", status: 127)
    }

    func run() throws -> Int32 {
        let process = Process()
        process.executableURL = try executable()
        process.arguments = Array(command.dropFirst())
        var env = ProcessInfo.processInfo.environment
        var loaded: [String: Credential] = [:]
        func record(_ name: String) throws -> Credential {
            if let existing = loaded[name] { return existing }
            let item = try Vault.load(name)
            loaded[name] = item
            return item
        }
        for binding in bindings {
            let item = try record(binding.name)
            if binding.username {
                guard let user = item.username else { throw VaultError("This entry has no username.") }
                env[binding.variable] = user
            } else {
                env[binding.variable] = item.value
            }
        }
        let bytes = try input.map { Data(try record($0).value.utf8) }
        let redact = loaded.values.flatMap { [$0.value, $0.username].compactMap { $0 } }
        process.environment = env
        let out = Pipe(), err = Pipe(), source = Pipe()
        process.standardOutput = out
        process.standardError = err
        if bytes != nil { process.standardInput = source }
        do { try process.run() } catch { throw VaultError("Could not launch the command.", status: 126) }

        // Pump all three pipes concurrently so large writes cannot deadlock.
        signal(SIGPIPE, SIG_IGN)
        let group = DispatchGroup()
        func pump(_ from: FileHandle, _ to: FileHandle) {
            DispatchQueue.global().async(group: group) {
                var filter = OutputFilter(redact)
                defer { try? from.close() }
                while true {
                    let incoming = from.availableData
                    let clean = filter.accept(incoming, final: incoming.isEmpty)
                    if !clean.isEmpty {
                        do { try to.write(contentsOf: clean) } catch { return }
                    }
                    if incoming.isEmpty { break }
                }
            }
        }
        pump(out.fileHandleForReading, .standardOutput)
        pump(err.fileHandleForReading, .standardError)
        if let bytes {
            DispatchQueue.global().async(group: group) {
                let pipe = source.fileHandleForWriting
                defer { try? pipe.close() }
                try? pipe.write(contentsOf: bytes)
            }
        }
        process.waitUntilExit()
        group.wait()
        return (process.terminationReason == .uncaughtSignal ? 128 : 0) + process.terminationStatus
    }
}
