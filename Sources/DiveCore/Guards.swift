import Foundation

/// A URL whose query or fragment could carry what's on screen (a code, a long token) out to its host.
public enum URLGuard {
    public static func carriesData(_ url: URL) -> Bool {
        let tail = [url.query(percentEncoded: false), url.fragment(percentEncoded: false)].compactMap { $0 }.joined()
        return tail.count > 64 || tail.contains(/\d{6,}/)
    }

    /// The host's own name appears in what the user said: "amazon" for www.amazon.co.uk, "you tube" for youtube.com.
    public static func wasSaid(_ host: String, in utterances: [String]) -> Bool {
        let labels = host.lowercased().split(separator: ".").map(String.init).filter { $0 != "www" }
        let names = labels.dropLast().filter { $0.count >= 3 }
        let said = utterances.map { $0.lowercased() }
        return names.contains { name in
            said.contains { $0.contains(name) || $0.replacingOccurrences(of: " ", with: "").contains(name) }
        }
    }
}
