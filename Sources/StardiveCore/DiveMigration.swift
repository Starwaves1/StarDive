import Foundation

/// Moves the data the app kept while it was called Dive (until 2026-12-17) into Stardive's folders.
/// Each item moves by rename only when it exists at the old path and nothing is at the new one: it never overwrites,
/// and a second run does nothing. Builds, caches and helper scripts stay behind; Stardive rebuilds what it needs.
public enum DiveMigration {
    public struct Item: Sendable, Equatable {
        /// Relative to the home folder.
        public let from: String
        public let to: String
    }

    public static let items: [Item] = [
        Item(from: ".local/share/dive/settings.json", to: ".local/share/stardive/settings.json"),
        Item(from: ".local/share/dive/memory", to: ".local/share/stardive/memory"),
        Item(from: ".local/share/dive/usage.jsonl", to: ".local/share/stardive/usage.jsonl"),
        Item(from: ".local/share/dive/scratch", to: ".local/share/stardive/scratch"),
        Item(from: ".local/share/dive/dive.log", to: ".local/share/stardive/stardive.log"),
        Item(from: ".config/dive/config.toml", to: ".config/stardive/config.toml"),
    ]

    /// One line per item moved, kept because both exist, or failed. Items missing at the old path say nothing.
    @discardableResult
    public static func run(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let fm = FileManager.default
        var report: [String] = []
        for item in items {
            let from = home.appending(path: item.from), to = home.appending(path: item.to)
            guard fm.fileExists(atPath: from.path) else { continue }
            if fm.fileExists(atPath: to.path) {
                report.append("kept ~/\(item.from): ~/\(item.to) already exists")
                continue
            }
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: from, to: to)
                report.append("moved ~/\(item.from) to ~/\(item.to)")
            } catch {
                report.append("couldn't move ~/\(item.from): \(error.localizedDescription)")
            }
        }
        return report
    }
}
