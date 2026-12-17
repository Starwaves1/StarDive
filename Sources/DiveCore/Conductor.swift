import CoreGraphics
import Foundation

/// Dive's decisions about speech, sessions and replies, kept apart from the windows and processes that carry them out.
public struct Conductor: Sendable {
    public enum Speech: Sendable, Equatable {
        case stop
        case startNew(String)
        case followUp(String)
        /// An answer with no task left to answer.
        case bareAnswer
    }

    public static let bareAnswerReply = "That task ended. Say the whole thing."

    public private(set) var lifecycle: TaskLifecycle
    public var replies = Replies()
    public private(set) var mouse = MouseStop()
    /// What the user said during the current task, for checking hosts the user named.
    public private(set) var saidThisTask: [String] = []
    private var secureInput = false
    private var lastActivity: Date?
    private var stallShown = false
    public static let stallLimit: TimeInterval = 60
    public static let stallNotice = "Seems stuck. Esc Esc to stop."

    public init(lifecycle: TaskLifecycle = TaskLifecycle()) {
        self.lifecycle = lifecycle
    }

    /// What finished speech does. A bare stop never waits for Claude.
    public mutating func heard(_ text: String, at now: Date) -> Speech {
        if Utterance.isStop(text) { return .stop }
        if lifecycle.destination(at: now) == .startNew, Utterance.isBareAnswer(text) { return .bareAnswer }
        replies.userAnswered()
        noteActivity(at: now)
        switch lifecycle.route(speechAt: now) {
        case .startNew:
            _ = replies.takeNote()
            saidThisTask = [text]
            return .startNew(text)
        case .followUp:
            saidThisTask.append(text)
            return .followUp(replies.takeNote().map { "\($0)\n\n\(text)" } ?? text)
        }
    }

    public mutating func stopped(pointer: CGPoint, at now: Date) {
        lifecycle.stop()
        replies.sessionEnded()
        replies.say(Bubble("Stopped."), pointer: pointer, at: now)
    }

    public mutating func finished(_ result: String, pointer: CGPoint, at now: Date) -> Int? {
        lifecycle.taskFinished(at: now)
        return replies.finish(result, pointer: pointer, at: now)
    }

    /// The user's own mouse event (Dive's are filtered out by the caller). True when the running task should stop.
    public mutating func physicalMouse(_ event: MouseStop.Event) -> Bool {
        guard lifecycle.phase == .working else {
            mouse = MouseStop()
            return false
        }
        return mouse.shouldStop(after: event)
    }

    /// Secure input hides keys from Dive, so Esc Esc can't work; says so once each time it turns on during a task.
    public mutating func secureInput(_ on: Bool, pointer: CGPoint, at now: Date) {
        defer { secureInput = on }
        guard on, !secureInput, lifecycle.phase == .working else { return }
        replies.say(Bubble(Self.secureInputNotice), pointer: pointer, at: now)
    }

    public func named(host: String) -> Bool {
        URLGuard.wasSaid(host, in: saidThisTask)
    }

    public mutating func activity(at now: Date) {
        lifecycle.activity()
        noteActivity(at: now)
    }

    private mutating func noteActivity(at now: Date) {
        lastActivity = now
        stallShown = false
    }

    /// A working task with nothing from Claude for `stallLimit` says so once.
    public mutating func checkStall(pointer: CGPoint, at now: Date) {
        guard lifecycle.phase == .working, !stallShown, let last = lastActivity, now.timeIntervalSince(last) >= Self.stallLimit else { return }
        stallShown = true
        replies.say(Bubble(Self.stallNotice), pointer: pointer, at: now)
    }

    public mutating func sessionExited() {
        lifecycle.sessionExited()
        replies.sessionEnded()
    }

    public mutating func couldNotStart() {
        sessionExited()
    }

    public mutating func expireIfQuiet(at now: Date) -> Bool {
        guard lifecycle.expireIfQuiet(at: now) else { return false }
        replies.sessionEnded()
        return true
    }
}

/// The user's own mouse during a task: a click, or a drag past `dragLimit`, means stop.
public struct MouseStop: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        case down(CGPoint), dragged(CGPoint), up(CGPoint)
    }

    public static let dragLimit: CGFloat = 150
    private var downAt: CGPoint?

    public init() {}

    public mutating func shouldStop(after event: Event) -> Bool {
        switch event {
        case .down(let p):
            downAt = p
            return false
        case .dragged(let p):
            guard let start = downAt else { return false }
            return hypot(p.x - start.x, p.y - start.y) > Self.dragLimit
        case .up:
            defer { downAt = nil }
            return downAt != nil
        }
    }
}

extension Conductor {
    public static let secureInputNotice = "Esc Esc is off here; click to stop"
}
