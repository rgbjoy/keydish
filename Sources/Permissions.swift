import Foundation
import CryptoKit
import LocalAuthentication

enum Gate: String, CaseIterable, Codable {
    case deny, touch, mac, allow
    var label: String {
        switch self {
        case .deny: "Never"
        case .touch: "Touch ID only"
        case .mac: "Mac authentication"
        case .allow: "Without approval"
        }
    }
    static func strictest(_ gates: [Gate]) -> Gate {
        if gates.contains(.deny) { return .deny }
        if gates.contains(.touch) { return .touch }
        return gates.contains(.mac) ? .mac : .allow
    }
    var policy: LAPolicy { self == .touch ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication }
    func context() throws -> LAContext {
        guard self == .mac || self == .touch else { throw denied("Authentication unavailable.") }
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        if self == .touch { context.localizedFallbackTitle = "" }
        guard context.canEvaluatePolicy(policy, error: nil), self != .touch || context.biometryType == .touchID else {
            throw denied(self == .touch ? "Touch ID is unavailable or locked." : "Mac authentication is unavailable.")
        }
        return context
    }

    static var suggested: Gate {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID ? .touch : .mac
    }
}

enum UseMode: String, CaseIterable, Codable {
    case blocked, ask, once, timed, always
    var label: String {
        switch self {
        case .blocked: "App only"
        case .ask: "Ask every time"
        case .once: "One run"
        case .timed: "Time limit"
        case .always: "Unattended"
        }
    }
    var symbol: String {
        switch self {
        case .blocked: "lock.fill"
        case .ask: "hand.raised.fill"
        case .once: "1.circle.fill"
        case .timed: "clock.fill"
        case .always: "bolt.fill"
        }
    }
    var explanation: String {
        switch self {
        case .blocked: "Hide this entry from the CLI and deny all command access."
        case .ask: "Review the program, folder and arguments before each run."
        case .once: "The next eligible launch uses the grant, even if the program fails."
        case .timed: "Allow runs without a prompt until the timer ends. Running programs keep their access."
        case .always: "Any local process running as you can request this credential within its rules."
        }
    }
}

enum Delivery: String, Codable, CaseIterable {
    case both, stdin, environment, username
    var label: String {
        switch self {
        case .both: "Standard input or environment"
        case .stdin: "Standard input only"
        case .environment: "Environment only"
        case .username: "Username only"
        }
    }
}

func denied(_ reason: String) -> KeydishError { KeydishError(reason, status: 5) }

func canonical(_ path: String) throws -> String {
    guard let result = realpath(path, nil) else { throw denied("Path unavailable. Check the program or folder.") }
    defer { free(result) }
    guard let string = String(validatingUTF8: result) else { throw denied("Unreadable path.") }
    return string
}

struct Program: Codable, Equatable {
    let path: String
    let fingerprint: Data

    init(_ file: String) throws {
        path = try canonical(file)
        guard FileManager.default.isExecutableFile(atPath: path),
              try URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw denied("Choose an executable file.") }
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty {
            hash.update(data: block)
        }
        fingerprint = Data(hash.finalize())
    }
}

struct Permissions: Codable, Equatable {
    var use: UseMode = .ask
    var approval: Gate = .suggested
    var minutes = 15
    var deadline: Date?
    var consumed = false
    var listed = true
    var delivery: Delivery = .both
    var shareUsername = true
    var replace: Gate = .deny
    var remove: Gate = .deny
    var reveal: Gate = .suggested
    var program: Program?
    var folder: String?

    var available: Bool { use != .blocked }
    var discoverable: Bool { available && listed }
    func summary(login: Bool) -> String {
        guard available else { return "Only available in the Mac app" }
        var parts: [String] = []
        if delivery != .both { parts.append(delivery.label) }
        if login && !shareUsername && [.both,.environment].contains(delivery) { parts.append("No username") }
        if program != nil { parts.append("One program") }
        if folder != nil { parts.append("One folder") }
        if !listed { parts.append("Unlisted") }
        if replace != .deny { parts.append("Replace · \(replace.label)") }
        if remove != .deny { parts.append("Remove · \(remove.label)") }
        return parts.joined(separator: "  ·  ")
    }

    var admin: Gate {
        let gates = [reveal, replace, remove, use == .ask ? approval : .allow]
        return gates.contains(.touch) ? .touch : .mac
    }

    func validate(template: Bool = false) throws {
        guard [.touch, .mac].contains(approval), reveal != .allow,
              [5, 15, 60, 480, 1440].contains(minutes),
              (use == .timed && !template) == (deadline != nil),
              !consumed || (use == .once && !template),
              folder?.hasPrefix("/") != false, program?.path.hasPrefix("/") != false,
              program == nil || program?.fingerprint.count == 32,
              !(template && delivery == .username)
        else { throw denied("Invalid permissions. No access granted.") }
    }

    func issued(at now: Date = Date()) -> Self {
        var value = self
        value.deadline = use == .timed ? now.addingTimeInterval(Double(minutes * 60)) : nil
        value.consumed = false
        return value
    }

    func state(at now: Date) -> String {
        if use == .once && consumed { return "Used" }
        if use == .timed, let deadline {
            if deadline <= now { return "Expired" }
            return "\(Int(ceil(deadline.timeIntervalSince(now) / 60))) min left"
        }
        return use.label
    }

    func check(_ request: Request, at now: Date = Date()) throws -> Gate {
        try validate()
        guard available else { throw denied("This entry is private.") }
        guard !consumed else { throw denied("The single use has been spent.") }
        if let deadline, deadline <= now { throw denied("The time limit has expired.") }
        if request.input && ![.both, .stdin].contains(delivery) { throw denied("Standard input is disabled.") }
        if request.environment && ![.both, .environment].contains(delivery) { throw denied("Secret environment variables are disabled.") }
        if request.user && (delivery == .stdin || (!shareUsername && delivery != .username)) {
            throw denied("Sharing the username is disabled.")
        }
        if let folder {
            let path = Array(request.folder.utf8), root = Array(folder.utf8)
            guard path == root || path.starts(with: root + (folder == "/" ? [] : [47])) else {
                throw denied("This command is outside the allowed folder.")
            }
        }
        if let program {
            guard program.path.utf8.elementsEqual(request.path.utf8),
                  try Program(request.path).fingerprint == program.fingerprint else {
                throw denied("Program path or contents differ from the approved executable.")
            }
        }
        return use == .ask ? approval : .allow
    }
}

struct Request {
    let path: String
    let folder: String
    let input: Bool
    let environment: Bool
    let user: Bool
}

struct Preferences: Codable, Equatable {
    var initialized = false
    var paused = false
    var create: Gate = .allow
    var defaults = Permissions()
    var revision = UUID()

    func requireActive() throws {
        guard !paused else { throw denied("Agent access is paused. Resume in the Mac app.") }
    }
    var admin: Gate { create == .touch ? .touch : defaults.admin }
}
