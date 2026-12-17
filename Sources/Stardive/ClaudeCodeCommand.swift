import StardiveCore
import Foundation

/// `stardive claude-code [--model M] [--cwd DIR] TASK`: runs a Claude Code subtask the way Stardive does after a grant, and
/// prints its steps, its result as Stardive's Claude would get it, and its usage.
enum ClaudeCodeCommand {
    static func run(_ args: [String]) async -> Never {
        var model = "sonnet", cwd: String?, task: [String] = []
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--model": model = args[i + 1]; i += 1
            case "--cwd": cwd = args[i + 1]; i += 1
            default: task.append(args[i])
            }
            i += 1
        }
        let start = Date()
        let box = SessionBox()
        do {
            box.session = try ClaudeCodeTask.start(task: task.joined(separator: " "), model: model, directory: cwd.map(ClaudeCodeTask.expanded) ?? ClaudeCodeTask.defaultDirectory, onEvent: { event in
                let t = String(format: "%6.2fs", Date().timeIntervalSince(start))
                switch event {
                case .toolCall(_, let name, let input): print("\(t) \(StepSummary.claudeCode(name, input))")
                case .usage(let result): print("\(t) usage \(RunCommand.usageLine(result))")
                case .finished(let isError, let result, _, _):
                    print("\(t) finished error=\(isError): \(ClaudeCodeTask.trim(result))")
                    box.session?.stop()
                    exit(isError ? 1 : 0)
                default: break
                }
                fflush(stdout)
            }, onExit: { state in
                print("exited \(state)")
                exit(1)
            })
        } catch {
            print("error: \(error)")
            exit(1)
        }
        while true { try? await Task.sleep(for: .seconds(3600)) }
    }
}
