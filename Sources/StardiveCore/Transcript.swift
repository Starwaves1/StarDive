import Foundation

/// One hold's speech, in order. Apple's on-device recognizer starts a fresh transcription after a pause, so its
/// latest result holds only the newest segment; earlier segments are kept here.
public struct Transcript: Sendable, Equatable {
    private var committed: [String] = []
    private var current = ""

    public init() {}

    public var text: String {
        (committed + [current]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// A recognizer result. `segmentEnded`: the recognizer marked this segment finished (its metadata arrived).
    public mutating func receive(_ result: String, segmentEnded: Bool) {
        let result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return }
        let before = (committed.isEmpty ? [] : [committed.joined(separator: " ")]).first ?? ""
        if !before.isEmpty, Self.key(result).hasPrefix(Self.key(before)) {
            committed = []
        } else if Self.restarted(from: current, to: result) {
            committed.append(current)
        }
        current = result
        if segmentEnded {
            committed.append(current)
            current = ""
        }
    }

    /// Without the recognizer's segment flag, a partial counts as a new segment only when it is shorter than the one
    /// before and starts differently; anything else is a revision of the same segment.
    static func restarted(from old: String, to new: String) -> Bool {
        let (a, b) = (key(old), key(new))
        guard !a.isEmpty, !b.isEmpty, b.count < a.count else { return false }
        return a.split(separator: " ").first != b.split(separator: " ").first
    }

    static func key(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
