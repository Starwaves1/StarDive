import DiveCore
import Foundation

/// `dive run [--fake DIR] [--actions FILE] [--followup TEXT --after N] [--results N] TASK`
/// Headless: runs one task and prints timestamped events. Used for the fake-screen spike.
enum RunCommand {
    static func run(_ args: [String]) async -> Never {
        var options = SessionOptions()
        var followup: String?
        var followupAfter = 1
        var results = 1
        var task: [String] = []
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--fake": options.fakeFixture = args[i + 1]; i += 1
            case "--actions": options.actionLog = args[i + 1]; i += 1
            case "--model": options.model = args[i + 1]; i += 1
            case "--followup": followup = args[i + 1]; i += 1
            case "--after": followupAfter = Int(args[i + 1]) ?? 1; i += 1
            case "--results": results = Int(args[i + 1]) ?? 1; i += 1
            default: task.append(args[i])
            }
            i += 1
        }

        let (followupText, followupAt, resultsToWait) = (followup, followupAfter, results)
        let start = Date()
        let stamp: @Sendable () -> String = { String(format: "%7.2fs", Date().timeIntervalSince(start)) }
        let box = SessionBox()
        let session: AgentSession
        do {
            session = try SessionFactory.make(options: options, onEvent: { event in
                print("\(stamp()) \(describe(event))")
                fflush(stdout)
                switch event {
                case .toolResult:
                    if let followup = followupText, box.countResult() == followupAt {
                        print("\(stamp()) >> follow-up: \(followup)")
                        try? box.session?.send(followup)
                    }
                case .finished:
                    guard box.countFinished() >= resultsToWait else { break }
                    box.session?.stop()
                    exit(0)
                default: break
                }
            }, onExit: { state in
                print("\(stamp()) exited \(state)")
                if let tail = box.session?.stderrTail, !tail.isEmpty { print("stderr: \(tail)") }
                exit(state == .stopped ? 0 : 1)
            })
            box.session = session
            try session.start()
            try session.send(task.joined(separator: " "))
        } catch {
            print("error: \(error)")
            exit(1)
        }
        while true { try? await Task.sleep(for: .seconds(3600)) }
    }

    static func describe(_ event: AgentEvent) -> String {
        switch event {
        case .started(let model, let tools, let servers):
            "started model=\(model) tools=\(tools) mcp=\(servers)"
        case .text(let text):
            "say: \(text)"
        case .toolCall(_, let name, let input):
            "call \(name) \(input.filter { $0.key != "text" }.mapValues { $0.double.map { String(Int($0)) } ?? $0.string ?? "?" })"
        case .toolResult(_, let isError, let text):
            "result\(isError ? " ERROR" : ""): \(text.prefix(160))"
        case .finished(let isError, let result, let turns, let ms):
            "finished error=\(isError) turns=\(turns) \(ms)ms: \(result.prefix(200))"
        }
    }
}

final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var results = 0
    private var _session: AgentSession?

    var session: AgentSession? {
        get { lock.withLock { _session } }
        set { lock.withLock { _session = newValue } }
    }

    private var finished = 0

    func countResult() -> Int { lock.withLock { results += 1; return results } }
    func countFinished() -> Int { lock.withLock { finished += 1; return finished } }
}
