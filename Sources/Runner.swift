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
        let usage = KeydishError("Use run with --stdin NAME, --env VAR=NAME or --user VAR=NAME, then -- COMMAND [ARGS].")
        guard let split = args.firstIndex(of: "--"), split > 0, split % 2 == 0, split + 1 < args.count else { throw usage }
        command = Array(args[(split+1)...])
        for index in stride(from: 0, to: split, by: 2) {
            let option = args[index], source = args[index+1]
            if option == "--stdin" && input == nil {
                try KeychainStore.validate(source)
                input = source
            } else if option == "--env" || option == "--user" {
                let fields = source.split(separator: "=", maxSplits: 1)
                guard fields.count == 2 else { throw usage }
                let key = String(fields[0]), name = String(fields[1])
                guard key.wholeMatch(of: /[A-Za-z_][A-Za-z_0-9]*/) != nil,
                      !bindings.contains(where: { $0.variable == key }) else {
                    throw KeydishError("Use a valid environment variable name only once per command.")
                }
                try KeychainStore.validate(name)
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
        throw KeydishError("Command not found or not executable.", status: 127)
    }

    private struct Plan: Equatable {
        let prefs: Preferences
        let entries: [Entry]
        let path: String
        let folder: String
        let gate: Gate
    }

    private func plan() throws -> Plan {
        let prefs = try KeychainStore.preferences()
        try prefs.requireActive()
        let path = try canonical(executable().path)
        let folder = try canonical(".")
        let names = Set(bindings.map(\.name) + [input].compactMap { $0 }).sorted()
        let entries = try names.map { try KeychainStore.entry($0, forAgent: true) }
        let gates = try entries.map { entry in
            let selected = bindings.filter { $0.name == entry.name }
            let user = selected.contains(where: \.username)
            if user && !entry.isLogin { throw KeydishError("This entry has no username.") }
            return try entry.permissions.check(Request(path: path, folder: folder, input: input == entry.name,
                environment: selected.contains { !$0.username }, user: user))
        }
        return Plan(prefs: prefs, entries: entries, path: path, folder: folder, gate: Gate.strictest(gates))
    }

    private func review(_ request: Plan) -> String {
        var lines = ["Program  " + String(reflecting: request.path), "Folder   " + String(reflecting: request.folder)]
        if let input { lines.append("stdin    \(input)") }
        for item in bindings { lines.append("\(item.variable) ← \(item.name) (\(item.username ? "username" : "value"))") }
        for (position, value) in command.dropFirst().enumerated() { lines.append("arg \(position+1)    " + String(reflecting: value)) }
        if request.entries.contains(where: { $0.permissions.use == .once }) { lines.append("This spends a one-run grant.") }
        return lines.joined(separator: "\n")
    }

    func run(interactive: Bool, checkOnly: Bool) throws -> Int32 {
        let before = try plan()
        if checkOnly {
            guard before.gate == .allow else { throw KeydishError("Approval required (\(before.gate.label)).", status: 6) }
            print("Allowed. No command ran and no grant was spent.")
            return 0
        }
        let reviewedProgram = before.gate == .allow ? nil : try Program(before.path)
        try Approval.request(before.gate, action: "Allow \(URL(fileURLWithPath: before.path).lastPathComponent) to use \(before.entries.count) Keydish \(before.entries.count == 1 ? "entry" : "entries")?",
                             detail: review(before), interactive: interactive)
        let process = Process()
        let out = Pipe(), err = Pipe(), source = Pipe()
        process.standardOutput = out
        process.standardError = err
        if input != nil { process.standardInput = source }

        let (bytes, redact): (Data?, [String]) = try KeychainStore.locked {
            let current = try plan()
            guard before == current else { throw KeychainStore.conflict }
            if let reviewedProgram, reviewedProgram != (try Program(current.path)) { throw KeychainStore.conflict }
            let loaded = try Dictionary(uniqueKeysWithValues: current.entries.map { ($0.name, try KeychainStore.load($0)) })
            var redact: [String] = []
            var env = ProcessInfo.processInfo.environment
            for binding in bindings {
                guard let item = loaded[binding.name],
                      let value = binding.username ? item.username : item.value else { throw KeychainStore.conflict }
                env[binding.variable] = value
                redact.append(value)
            }
            let bytes = try input.map { name -> Data in
                guard let item = loaded[name] else { throw KeychainStore.conflict }
                redact.append(item.value)
                return Data(item.value.utf8)
            }
            process.executableURL = URL(fileURLWithPath: current.path)
            process.arguments = Array(command.dropFirst())
            process.environment = env
            // Spend before launching. A failure can burn a grant but never restore one.
            for entry in current.entries where entry.permissions.use == .once {
                guard let credential = loaded[entry.name] else { throw KeychainStore.conflict }
                var next = entry.permissions
                next.consumed = true
                try KeychainStore.save(entry.name, credential, next, replacing: entry)
                KeychainStore.notify()
            }
            guard current.entries.allSatisfy({ ($0.permissions.deadline ?? .distantFuture) > Date() }) else {
                throw denied("The time limit has expired.")
            }
            do { try process.run() } catch { throw KeydishError("Could not launch the command.", status: 126) }
            return (bytes, redact)
        }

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
