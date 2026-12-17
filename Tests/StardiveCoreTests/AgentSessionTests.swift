import Darwin
import Foundation
import Testing
@testable import StardiveCore

/// Runs AgentSession against small shell scripts standing in for `claude`.
@Suite(.serialized)
struct AgentSessionTests {
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [AgentEvent] = []
        private var _exit: AgentSession.State?
        func add(_ e: AgentEvent) { lock.withLock { _events.append(e) } }
        func exited(_ s: AgentSession.State) { lock.withLock { _exit = s } }
        var events: [AgentEvent] { lock.withLock { _events } }
        var exit: AgentSession.State? { lock.withLock { _exit } }
    }

    func session(_ script: String, _ rec: Recorder) throws -> AgentSession {
        let dir = FileManager.default.temporaryDirectory.appending(path: "stardive-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return AgentSession(
            command: .init(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"], workingDirectory: dir.path),
            onEvent: rec.add, onExit: rec.exited
        )
    }

    func eventually(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func deliversEventsInOrderThenExits() async throws {
        let rec = Recorder()
        let s = try session(#"""
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"one"}]}}'
        echo 'garbage'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"done","num_turns":1,"duration_ms":5}'
        exit 3
        """#, rec)
        try s.start()
        #expect(await eventually { rec.exit != nil })
        #expect(rec.events == [.text("one"), .finished(isError: false, result: "done", turns: 1, durationMs: 5)])
        #expect(rec.exit == .exited(status: 3))
        #expect(throws: AgentSession.SessionError.notRunning) { try s.send("late") }
    }

    @Test func sendWritesStreamJSONToStdin() async throws {
        let rec = Recorder()
        let s = try session(#"""
        read line
        case "$line" in *'"content":"open notes"'*) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"heard it"}]}}';; esac
        """#, rec)
        try s.start()
        try s.send("open notes")
        #expect(await eventually { rec.exit != nil })
        #expect(rec.events == [.text("heard it")])
    }

    @Test func stopKillsTheWholeProcessGroupAndIsFinal() async throws {
        let rec = Recorder()
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "stardive-grandchild-\(UUID().uuidString)")
        let s = try session("""
        sleep 300 &
        echo $! > '\(pidFile.path)'
        while true; do echo '{"type":"assistant","message":{"content":[{"type":"text","text":"tick"}]}}'; sleep 0.01; done
        """, rec)
        try s.start()
        #expect(await eventually { rec.events.count >= 3 })
        let grandchild = pid_t(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        #expect(kill(grandchild, 0) == 0)

        s.stop()
        let countAtStop = rec.events.count
        #expect(s.state == .stopped)
        #expect(throws: AgentSession.SessionError.notRunning) { try s.send("do it anyway") }
        #expect(await eventually { rec.exit == .stopped })
        #expect(await eventually { kill(grandchild, 0) != 0 })
        #expect(kill(s.pid, 0) != 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rec.events.count == countAtStop)
        s.stop()
        #expect(s.state == .stopped)
    }

    @Test func spawnFailureThrows() throws {
        let rec = Recorder()
        let s = AgentSession(
            command: .init(executable: "/nonexistent/claude", arguments: [], environment: [:], workingDirectory: "/"),
            onEvent: rec.add
        )
        #expect(throws: AgentSession.SessionError.self) { try s.start() }
    }
}
