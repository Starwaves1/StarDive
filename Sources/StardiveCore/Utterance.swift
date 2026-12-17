import Foundation

/// What a short utterance means on its own, decided locally without asking Claude.
public enum Utterance {
    static let stopWords: Set<String> = ["stop", "cancel", "wait", "no", "nope", "dont", "nevermind"]
    static let stopFillers: Set<String> = ["it", "please", "hold", "on", "never", "mind", "that"]
    static let answerWords: Set<String> = ["the", "one", "that", "this", "first", "second", "third", "fourth", "last", "other",
                                           "top", "bottom", "left", "right", "both", "neither", "none", "two", "three", "four",
                                           "1", "2", "3", "4", "yes", "no", "yeah", "nope", "ok", "okay", "sure", "please"]

    /// Lowercased words without punctuation; "don't" → "dont", "never mind" → "never", "mind".
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// The whole utterance is a stop: "stop", "no no", "wait, stop", "never mind", "don't". "No" in a longer request isn't.
    public static func isStop(_ text: String) -> Bool {
        var words = words(text)
        if let i = words.firstIndex(of: "never"), words.indices.contains(i + 1), words[i + 1] == "mind" {
            words.replaceSubrange(i...i + 1, with: ["nevermind"])
        }
        guard (1...5).contains(words.count), words.contains(where: stopWords.contains) else { return false }
        return words.allSatisfy { stopWords.contains($0) || stopFillers.contains($0) }
    }

    /// Just "no" ("no", "nope", "no no"), which answers a question rather than stopping when one is waiting.
    public static func isNo(_ text: String) -> Bool {
        let words = words(text)
        return (1...3).contains(words.count) && words.allSatisfy { ["no", "nope", "nah"].contains($0) }
    }

    /// Only makes sense as an answer to a question: "yes", "the second one", "that one".
    public static func isBareAnswer(_ text: String) -> Bool {
        let words = words(text)
        return (1...4).contains(words.count) && words.allSatisfy(answerWords.contains)
    }
}
