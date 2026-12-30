import Foundation
import Darwin
import CryptoKit

// Keep a partial match across pipe reads. This covers accidental literal output,
// not transformed data or a deliberately untrusted program.
struct OutputFilter {
    private let patterns: [Data]
    private let overlap: Int
    private var pending = Data()
    init(_ values: [String]) {
        patterns = Set(values.filter { !$0.isEmpty }.map { Data($0.utf8) }).sorted { $0.count > $1.count }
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

// A PID alone can be reused. Bind a repeat to one live direct parent owned by
// this user. This identifies a process, not a person or agent inside that process.
struct CommandParent: Equatable, Codable {
    let pid: pid_t
    let seconds: UInt64
    let microseconds: UInt64

    init?(_ pid: pid_t = getppid()) {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_uid == getuid(), info.pbi_start_tvsec > 0 else { return nil }
        self.pid = pid
        seconds = info.pbi_start_tvsec
        microseconds = info.pbi_start_tvusec
    }
}

// Keep a reviewable scope and a digest, never the arguments or values.
struct CommandGrant: Equatable, Codable {
    struct Scope: Equatable, Codable {
        let parent: CommandParent
        let revision: UUID
        let folder: String
        let argumentCount: Int
        let variableCount: Int
        let usesInput: Bool
    }

    static let lifetime: TimeInterval = 15 * 60
    let path: String
    let digest: Data
    // Missing in 4.0. Read those records for migration but never honor the grant.
    let scope: Scope?
    private(set) var issuedAt: Date?
    private(set) var startTicks: UInt64?

    init?(program: Program, folder: String, project: Project, args: [String], revision: UUID) throws {
        guard let parent = CommandParent(), let split = args.firstIndex(of: "--"),
              split > 0, split + 1 < args.count else { return nil }
        let usesInput = args.prefix(split).contains("--stdin")
        scope = Scope(parent: parent, revision: revision, folder: folder, argumentCount: args.count - split - 2,
                      variableCount: split / 2 - (usesInput ? 1 : 0), usesInput: usesInput)

        path = program.path
        // Older clients must not treat a new short-lived grant as permanent.
        let fields = ["keydish.command.v2", program.path, program.fingerprint.base64EncodedString(), folder, project.id] + args
        let encoded = try JSONEncoder().encode(fields)
        digest = Data(SHA256.hash(data: encoded))
    }

    func issued(at now: Date = Date(), ticks: UInt64 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) -> Self {
        var saved = self
        saved.issuedAt = now
        saved.startTicks = ticks
        return saved
    }

    var expires: Date? { issuedAt?.addingTimeInterval(Self.lifetime) }

    func active(revision: UUID, at now: Date, ticks: UInt64 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) -> Bool {
        guard let scope, scope.revision == revision, let issuedAt, let expires, let startTicks,
              issuedAt <= now, now < expires, ticks >= startTicks,
              ticks - startTicks < UInt64(Self.lifetime * 1_000_000_000) else { return false }
        return CommandParent(scope.parent.pid) == scope.parent
    }

    func permits(_ request: CommandGrant?, at now: Date) -> Bool {
        guard let request, let scope, request.scope == scope, request.digest == digest,
              request.path.utf8.elementsEqual(path.utf8) else { return false }
        return active(revision: scope.revision, at: now)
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
    let project: Project
    private let arguments: [String]
    private var names: [String] { Set(bindings.map(\.name) + [input].compactMap { $0 }).sorted() }

    init(_ args: [String], project: Project) throws {
        self.project = project
        arguments = args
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
        let program: Program?
        let gate: Gate
        let grant: CommandGrant?
    }

    private func plan() throws -> Plan {
        let prefs = try KeychainStore.preferences()
        try prefs.requireActive()
        let path = try canonical(executable().path)
        let folder = try canonical(".")
        try project.recheck()
        let entries = try names.map { try KeychainStore.entry($0, project: project, forAgent: true) }
        guard !entries.contains(where: \.signing) else { throw denied("Signing keys can only sign locally.") }
        let trusted = entries.contains { $0.permissions.use == .trusted }
        let program = try trusted || entries.contains(where: { $0.permissions.program != nil }) ? Program(path) : nil
        let grant = try trusted ? program.flatMap {
            try CommandGrant(program: $0, folder: folder, project: project, args: arguments, revision: prefs.revision)
        } : nil
        let gates = try entries.map { entry in
            let selected = bindings.filter { $0.name == entry.name }
            let user = selected.contains(where: \.username)
            if user && !entry.isLogin { throw KeydishError("This entry has no username.") }
            return try entry.permissions.check(Request(path: path, folder: folder, input: input == entry.name,
                environment: selected.contains { !$0.username }, user: user, grant: grant))
        }
        var gate = Gate.strictest(gates)
        // Renewing a multi-entry command rewrites every grant, including any
        // that still match. Require the strictest authorization of the set.
        if gate != .allow && grant != nil && entries.allSatisfy({ $0.permissions.use == .trusted }) {
            gate = Gate.strictest(gates + entries.map(\.permissions.admin))
        }
        let reviewed = try gate == .allow ? program : program ?? Program(path)
        return Plan(prefs: prefs, entries: entries, path: path, folder: folder, program: reviewed, gate: gate, grant: grant)
    }

    private func review(_ request: Plan) -> String {
        var lines = ["Project  " + String(reflecting: project.description), "Program  " + String(reflecting: request.path), "Folder   " + String(reflecting: request.folder)]
        if let parent = request.grant?.scope?.parent {
            lines.append("Parent   PID \(parent.pid)")
        }
        if let input { lines.append("stdin    \(input)") }
        for item in bindings { lines.append("\(item.variable) ← \(item.name) (\(item.username ? "username" : "value"))") }
        for (position, value) in command.dropFirst().enumerated() { lines.append("arg \(position+1)    " + String(reflecting: value)) }
        if request.entries.contains(where: { $0.permissions.use == .once }) { lines.append("This spends a one-run grant.") }
        return lines.joined(separator: "\n")
    }

    @MainActor func run(interactive: Bool, checkOnly: Bool) throws -> Int32 {
        var tool = URL(fileURLWithPath: command[0]).lastPathComponent
        var request: Plan?
        do {
            let before = try plan()
            request = before
            tool = URL(fileURLWithPath: before.path).lastPathComponent
            return try launch(before, interactive: interactive, checkOnly: checkOnly) {
                for entry in before.entries {
                    Activity.record("Run", name: entry.name, project: project, program: tool,
                                    entryID: entry.activityID, automatic: before.gate == .allow)
                }
            }
        } catch {
            if !checkOnly {
                for name in names {
                    let id = request?.entries.first { $0.name == name }?.activityID
                    Activity.record("Run", name: name, project: project, program: tool, entryID: id, error: error)
                }
            }
            throw error
        }
    }

    @MainActor private func launch(_ before: Plan, interactive: Bool, checkOnly: Bool, started: () -> Void) throws -> Int32 {
        if checkOnly {
            guard before.gate == .allow else { throw KeydishError("Approval required (\(before.gate.label)).", status: 6) }
            print("Allowed. No command ran and no grant was spent.")
            return 0
        }
        let out = Pipe(), err = Pipe(), source = Pipe()
        if input == nil { try source.fileHandleForWriting.close() }
        let consent = try Approval.request(before.gate, action: "Allow \(URL(fileURLWithPath: before.path).lastPathComponent) to use \(before.entries.count) Keydish \(before.entries.count == 1 ? "entry" : "entries")?",
                             detail: review(before), interactive: interactive,
                             mayRemember: before.grant != nil && before.entries.allSatisfy { $0.permissions.use == .trusted })

        let (pid, bytes, redact): (pid_t, Data?, [String]) = try KeychainStore.locked {
            defer { consent.context?.invalidate() }
            let current = try plan()
            guard before == current else { throw KeychainStore.conflict }
            let loaded = try Dictionary(uniqueKeysWithValues: current.entries.map { ($0.name, try KeychainStore.load($0, context: consent.context)) })
            var redact: [String] = []
            // No caller variables or unrequested input in any access mode.
            guard let home = getpwuid(getuid())?.pointee.pw_dir else { throw denied("Home folder unavailable.") }
            var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                       "HOME": String(cString: home), "LANG": "en_US.UTF-8"]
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
            // Spend before launching. A failure can burn a grant but never restore one.
            let remembered = consent.remember ? current.grant?.issued() : nil
            for entry in current.entries where consent.remember || entry.permissions.use == .once {
                guard let credential = loaded[entry.name] else { throw KeychainStore.conflict }
                var next = entry.permissions
                if !consent.remember { next.consumed = true }
                try KeychainStore.save(entry.name, credential, next, replacing: entry,
                                       remembering: remembered)
                KeychainStore.notify()
            }
            // Recheck after potentially slow Keychain operations.
            if let reviewed = current.program, reviewed != (try Program(current.path)) { throw KeychainStore.conflict }
            try project.recheck()
            guard current.folder.utf8.elementsEqual(try canonical(".").utf8) else { throw KeychainStore.conflict }
            guard current.entries.allSatisfy({ ($0.permissions.deadline ?? .distantFuture) > Date() }) else {
                throw denied("The time limit has expired.")
            }
            if current.gate == .allow {
                for entry in current.entries where entry.permissions.use == .trusted {
                    guard entry.permissions.trusted?.permits(current.grant, at: Date()) == true,
                          current.grant?.scope?.parent.pid == getppid() else { throw KeychainStore.conflict }
                }
            }
            let pid = try Child.start(current.path, arguments: Array(command.dropFirst()), environment: env,
                                      input: source, output: out, error: err)
            return (pid, bytes, redact)
        }
        started()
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
        let status = try Child.wait(pid)
        group.wait()
        return status
    }
}

// Foundation.Process can normalize Unicode in environment variables like a file
// path. Spawn directly to deliver the same UTF-8 bytes that the filter protects.
private enum Child {
    private static let failure = KeydishError("Could not launch the command.", status: 126)

    private static func withVector<T>(_ values: [String],
                                      _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) throws -> T) throws -> T {
        var pointers: [UnsafeMutablePointer<CChar>?] = []
        defer {
            for case let p? in pointers {
                let count = strlen(p)
                memset_s(p, count, 0, count)
                free(p)
            }
        }
        for value in values {
            guard !value.utf8.contains(0), let p = strdup(value) else { throw failure }
            pointers.append(p)
        }
        pointers.append(nil)
        return try pointers.withUnsafeBufferPointer { try body($0.baseAddress!) }
    }

    static func start(_ path: String, arguments: [String], environment: [String:String],
                      input: Pipe, output: Pipe, error: Pipe) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw failure }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw failure }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { throw failure }
        let handles = [input.fileHandleForReading, output.fileHandleForWriting, error.fileHandleForWriting]
        for (index, handle) in handles.enumerated() {
            guard handle.fileDescriptor > STDERR_FILENO,
                  posix_spawn_file_actions_adddup2(&actions, handle.fileDescriptor, Int32(index)) == 0 else { throw failure }
        }
        var pid: pid_t = 0
        let result = try withVector([path] + arguments) { argv in
            try withVector(environment.map { $0.key + "=" + $0.value }) { envp in
                posix_spawn(&pid, path, &actions, &attributes, argv, envp)
            }
        }
        guard result == 0 else { throw failure }
        for handle in handles { try? handle.close() }
        return pid
    }

    static func wait(_ pid: pid_t) throws -> Int32 {
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED) < 0 {
            if errno != EINTR { throw KeydishError("Could not read command status.") }
        }
        return info.si_code == CLD_EXITED ? info.si_status : 128 + info.si_status
    }
}
