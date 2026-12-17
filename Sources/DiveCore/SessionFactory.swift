import Foundation

public struct SessionOptions: Sendable {
    public var fakeFixture: String?
    public var actionLog: String?
    public var model = "sonnet"

    public init(fakeFixture: String? = nil, actionLog: String? = nil) {
        self.fakeFixture = fakeFixture
        self.actionLog = actionLog
    }
}

public enum SessionFactory {
    public enum Failure: Error, CustomStringConvertible {
        case claudeNotFound
        public var description: String { "claude CLI not found in ~/.local/bin, ~/.claude/local, /opt/homebrew/bin or /usr/local/bin" }
    }

    /// A session whose MCP server is this same binary run as `dive mcp`, owned by this process.
    public static func make(
        options: SessionOptions,
        onEvent: @escaping @Sendable (AgentEvent) -> Void,
        onExit: @escaping @Sendable (AgentSession.State) -> Void
    ) throws -> AgentSession {
        guard let claude = ClaudeCommand.locateClaude() else { throw Failure.claudeNotFound }
        let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        var mcpArgs = ["mcp", "--owner", String(getpid())]
        if let fake = options.fakeFixture { mcpArgs += ["--fake", absolute(fake)] }
        if let log = options.actionLog { mcpArgs += ["--actions", absolute(log)] }

        let workdir = DiveLog.directory.appending(path: "session")
        try FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)

        let command = AgentSession.Command(
            executable: claude,
            arguments: ClaudeCommand.arguments(mcpExecutable: me, mcpArguments: mcpArgs, model: options.model),
            environment: ClaudeCommand.environment(from: ProcessInfo.processInfo.environment),
            workingDirectory: workdir.path
        )
        return AgentSession(command: command, onEvent: onEvent, onExit: onExit)
    }

    private static func absolute(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
