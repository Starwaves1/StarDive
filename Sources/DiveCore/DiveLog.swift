import Foundation

/// Append-only debug log of actions. Callers never pass typed text or speech.
public final class DiveLog: @unchecked Sendable {
    public static let shared = DiveLog(url: DiveLog.directory.appending(path: "dive.log"))

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share/dive")
    }

    private let url: URL
    private let lock = NSLock()
    private let formatter = ISO8601DateFormatter()

    public init(url: URL) {
        self.url = url
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    public func write(_ source: String, _ message: String) {
        let line = Data("\(formatter.string(from: Date())) [\(source) \(getpid())] \(message)\n".utf8)
        lock.withLock {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(line)
                try? handle.close()
            } else {
                try? line.write(to: url)
            }
        }
    }
}
