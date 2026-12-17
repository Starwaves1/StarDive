import Darwin
import Foundation

/// One `claude -p` process for one task. It runs in its own process group so `stop()`
/// takes the MCP server down with it. Stop is final: later events are dropped and `send` throws.
public final class AgentSession: @unchecked Sendable {
    public struct Command: Sendable {
        public var executable: String
        public var arguments: [String]
        public var environment: [String: String]
        public var workingDirectory: String

        public init(executable: String, arguments: [String], environment: [String: String], workingDirectory: String) {
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
            self.workingDirectory = workingDirectory
        }
    }

    public enum State: Sendable, Equatable {
        case notStarted
        case running
        case stopped
        case exited(status: Int32)
    }

    public enum SessionError: Error, Equatable {
        case notRunning
        case spawnFailed(errno: Int32)
    }

    private let command: Command
    private let onEvent: @Sendable (AgentEvent) -> Void
    private let onExit: @Sendable (State) -> Void
    private let lock = NSLock()
    private var _state: State = .notStarted
    private var _pid: pid_t = 0
    private var stdinFD: Int32 = -1
    private var _stderrTail = Data()

    public init(
        command: Command,
        onEvent: @escaping @Sendable (AgentEvent) -> Void,
        onExit: @escaping @Sendable (State) -> Void = { _ in }
    ) {
        self.command = command
        self.onEvent = onEvent
        self.onExit = onExit
    }

    public var state: State { lock.withLock { _state } }
    public var pid: pid_t { lock.withLock { _pid } }
    public var stderrTail: String { lock.withLock { String(decoding: _stderrTail, as: UTF8.self) } }

    public func start() throws {
        try lock.withLock {
            guard _state == .notStarted else { throw SessionError.notRunning }
            let (pid, stdin, stdout, stderr) = try spawn()
            _pid = pid
            stdinFD = stdin
            _state = .running
            Thread.detachNewThread { [self] in readLines(stdout) }
            Thread.detachNewThread { [self] in readStderr(stderr) }
        }
    }

    public func send(_ text: String) throws {
        try lock.withLock {
            guard _state == .running, stdinFD >= 0 else { throw SessionError.notRunning }
            let data = StreamJSON.userMessage(text)
            let ok = data.withUnsafeBytes { buf in
                var offset = 0
                while offset < buf.count {
                    let n = write(stdinFD, buf.baseAddress! + offset, buf.count - offset)
                    if n <= 0 { return false }
                    offset += n
                }
                return true
            }
            if !ok { throw SessionError.notRunning }
        }
    }

    /// Kills the whole process group at once. Safe to call repeatedly.
    public func stop() {
        lock.withLock {
            guard _state == .running else { return }
            _state = .stopped
            kill(-_pid, SIGKILL)
            kill(_pid, SIGKILL)
            closeStdin()
        }
    }

    private func closeStdin() {
        if stdinFD >= 0 { close(stdinFD); stdinFD = -1 }
    }

    private func spawn() throws -> (pid_t, Int32, Int32, Int32) {
        var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
        guard pipe(&inPipe) == 0, pipe(&outPipe) == 0, pipe(&errPipe) == 0 else {
            throw SessionError.spawnFailed(errno: errno)
        }
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(inPipe[1], F_SETFL, fcntl(inPipe[1], F_GETFL) | O_NONBLOCK)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, command.workingDirectory)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)

        let argv = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
        let envp = command.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, command.executable, &actions, &attr, argv, envp)
        close(inPipe[0]); close(outPipe[1]); close(errPipe[1])
        guard rc == 0 else {
            close(inPipe[1]); close(outPipe[0]); close(errPipe[0])
            throw SessionError.spawnFailed(errno: rc)
        }
        return (pid, inPipe[1], outPipe[0], errPipe[0])
    }

    private func readLines(_ fd: Int32) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            pending.append(contentsOf: buffer[0..<n])
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<newline]
                pending = Data(pending[(newline + 1)...])
                deliver(StreamJSON.events(fromLine: String(decoding: line, as: UTF8.self)))
            }
        }
        close(fd)
        reap()
    }

    private func deliver(_ events: [AgentEvent]) {
        for event in events {
            guard state == .running else { return }
            onEvent(event)
        }
    }

    private func readStderr(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            lock.withLock {
                _stderrTail.append(contentsOf: buffer[0..<n])
                if _stderrTail.count > 8192 { _stderrTail = _stderrTail.suffix(8192) }
            }
        }
        close(fd)
    }

    private func reap() {
        let pid = self.pid
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let final: State = lock.withLock {
            closeStdin()
            if _state == .running {
                let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
                _state = .exited(status: code)
            }
            return _state
        }
        onExit(final)
    }
}
