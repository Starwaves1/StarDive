import Foundation

/// A URL whose host, path, query or fragment could carry what's on screen (a code, a token) out to its host.
public enum URLGuard {
    public static let maxPath = 80
    public static let maxTail = 64

    public static func carriesData(_ url: URL) -> Bool {
        let host = url.host(percentEncoded: false) ?? ""
        let path = url.path(percentEncoded: false)
        let tail = [url.query(percentEncoded: false), url.fragment(percentEncoded: false)].compactMap { $0 }.joined()
        if url.user(percentEncoded: false) != nil || url.password(percentEncoded: false) != nil { return true }
        if host.split(separator: ".").contains(where: { $0.lowercased().hasPrefix("xn--") }) { return true }
        if tail.count > maxTail || path.count > maxPath { return true }
        let alphanumerics = (host + path + tail).filter { $0.isLetter || $0.isNumber }
        if alphanumerics.contains(/\d{6,}/) { return true }
        return (path.split(separator: "/") + tail.split(whereSeparator: { "&=?#".contains($0) })).contains { looksLikeToken($0) }
    }

    /// 24+ characters of base64/URL-safe alphabet mixing letters and digits: an encoded blob, not a word.
    static func looksLikeToken(_ part: Substring) -> Bool {
        part.count >= 24 && part.allSatisfy { $0.isLetter || $0.isNumber || "+/=_-".contains($0) }
            && part.contains(where: \.isNumber) && part.contains(where: \.isLetter)
    }

    static let secondLevels: Set<String> = ["co", "com", "org", "net", "gov", "ac", "edu"]

    /// "amazon.co.uk" for www.amazon.co.uk.
    public static func registrableDomain(_ host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host.lowercased() }
        let keep = labels.count >= 3 && labels.last!.count == 2 && secondLevels.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    /// The name a person would say for a host: "amazon" for www.amazon.co.uk, "evil" for amazon.evil.example.
    public static func registrableName(_ host: String) -> String? {
        registrableDomain(host).split(separator: ".").first.map(String.init)
    }

    /// Search pages of well-known sites, by exact registrable domain and path.
    static let searches: [String: [String]] = {
        var table: [String: [String]] = ["duckduckgo.com": ["/", "/html", "/html/"], "bing.com": ["/search"],
                                         "youtube.com": ["/results"], "spotify.com": ["/search"]]
        for tld in ["com", "co.uk", "ca", "de", "fr", "es", "it", "nl", "com.au"] { table["google." + tld] = ["/search"] }
        for tld in ["com", "co.uk", "ca", "de", "fr", "es", "it", "com.au", "co.jp"] { table["amazon." + tld] = ["/s"] }
        return table
    }()

    /// A search on a well-known search site: the query is what the user asked to look up, not data taken off the screen.
    public static func isSearch(_ url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false), url.user(percentEncoded: false) == nil,
              let paths = searches[registrableDomain(host)] else { return false }
        let path = url.path(percentEncoded: false)
        if registrableDomain(host) == "spotify.com" { return path.hasPrefix("/search/") || path == "/search" }
        let keys = Set((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { $0.name.lowercased() })
        return paths.contains(path) && !keys.isDisjoint(with: ["q", "query", "search_query", "k", "p"])
    }

    /// The user named the host's registrable name as a whole word, or two words run together ("you tube" for youtube.com).
    public static func wasSaid(_ host: String, in utterances: [String]) -> Bool {
        guard let name = registrableName(host), name.count >= 2 else { return false }
        return utterances.contains { utterance in
            let words = utterance.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            return words.contains(name) || zip(words, words.dropFirst()).contains { $0 + $1 == name }
        }
    }
}
