import Foundation
import CryptoKit
import Darwin

// The project comes from the real working directory. Never run project code
// or consult a shell variable, Git config, remote URL or repository secret.
struct Project: Codable, Equatable, Hashable {
    let root: String?
    let id: String

    static let global = Project(root: nil, id: "global")
    var label: String { root.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Global" }
    var description: String { root ?? "Global" }
    // The short ID distinguishes equal folder names without logging full paths.
    var activityLabel: String { root == nil ? "Global" : "\(id.prefix(8)) · \(label)" }
    var displayPath: String {
        guard let root else { return "Global" }
        return "\((root as NSString).abbreviatingWithTildeInPath) · \(id.prefix(8))"
    }

    static func current() throws -> Self { try at(".") }

    static func at(_ path: String) throws -> Self {
        let cwd = try canonical(path)
        var dir = URL(fileURLWithPath: cwd, isDirectory: true)
        var root = cwd
        while dir.path != "/" {
            var marker = stat()
            if lstat(dir.appendingPathComponent(".git").path, &marker) == 0 {
                root = dir.path
                break
            }
            guard errno == ENOENT else { throw denied("Cannot identify this project.") }
            dir.deleteLastPathComponent()
        }
        let folder = URL(fileURLWithPath: root, isDirectory: true)
        var info = stat()
        guard stat(root, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw denied("Choose an existing project folder.")
        }
        let volume = try folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        let identity = "\(volume ?? String(info.st_dev)):\(info.st_ino):\(root)"
        let digest = SHA256.hash(data: Data(identity.utf8))
        return Project(root: root, id: digest.map { String(format: "%02x", $0) }.joined())
    }

    func account(_ name: String) -> String { id + "." + name }

    func recheck() throws {
        if root != nil, try Self.current() != self { throw KeychainStore.conflict }
    }
}
