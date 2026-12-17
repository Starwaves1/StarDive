import StardiveCore
import Foundation

/// `stardive approval-eval [--timeout S]`: the approval classifier on twelve labelled utterances, through real Sonnet calls.
enum ApprovalEvalCommand {
    static let cases: [(String, ApprovalVerdict.Decision)] = [
        ("no, not for now", .no), ("no, I don't want it always", .no), ("I always forget", .notAnAnswer),
        ("nope, not even once", .no), ("yes", .once), ("sure, just this once", .once),
        ("keep it for the session", .session), ("always", .always), ("what's the weather", .notAnAnswer),
        ("go ahead", .once), ("nah", .no), ("do it every time", .always),
    ]

    static func run(_ args: [String]) async -> Never {
        let timeout = args.firstIndex(of: "--timeout").flatMap { Double(args[$0 + 1]) } ?? 5
        let classifier = ClaudeApprovalClassifier(timeout: timeout)
        let request = ConnectorRequest(connector: Connector(name: "Notion"), reason: "search your pricing notes", asked: Date())
        var right = 0
        var times: [Double] = []
        for (utterance, expected) in cases {
            let start = Date()
            let (verdict, _) = await classifier.classify(request, utterance: utterance)
            let seconds = Date().timeIntervalSince(start)
            times.append(seconds)
            let ok = verdict.decision == expected
            right += ok ? 1 : 0
            print(String(format: "%@ %5.2fs  %-42@ → %@ (%.2f)  expected %@", ok ? "✓" : "✗", seconds, "\"\(utterance)\"" as NSString,
                         verdict.decision.rawValue, verdict.confidence, expected.rawValue))
            fflush(stdout)
        }
        print(String(format: "accuracy %d/%d, median %.2fs", right, cases.count, times.sorted()[times.count / 2]))
        exit(0)
    }
}
