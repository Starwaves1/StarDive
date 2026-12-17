import Foundation

/// Per-session files for claude's `--mcp-config` and `--settings` (~/.local/share/stardive/run, folder 0700, files 0600),
/// so server definitions never show in `ps`. Deleted when the session ends and swept when the app starts.
public struct RunFiles: Sendable {
    public let directory: URL

    public init(directory: URL = StardiveLog.directory.appending(path: "run")) {
        self.directory = directory
    }

    /// The flags whose JSON values move into files.
    static let flags: Set<String> = ["--mcp-config", "--settings"]

    /// `arguments` with each of those flags' JSON replaced by the path of a private file holding it, and the files.
    public func externalize(_ arguments: [String]) throws -> (arguments: [String], files: [URL]) {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        var out = arguments
        var files: [URL] = []
        for i in out.indices.dropLast() where Self.flags.contains(out[i]) {
            let file = directory.appending(path: "\(UUID().uuidString)\(out[i] == "--settings" ? "-settings" : "-mcp").json")
            guard fm.createFile(atPath: file.path, contents: Data(out[i + 1].utf8), attributes: [.posixPermissions: 0o600]) else {
                throw DesktopError("cannot write \(file.lastPathComponent)")
            }
            files.append(file)
            out[i + 1] = file.path
        }
        return (out, files)
    }

    public func remove(_ files: [URL]) {
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    /// Leftovers from sessions that ended while the app wasn't running.
    public func sweep() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        remove(names.map { directory.appending(path: $0) })
    }
}
