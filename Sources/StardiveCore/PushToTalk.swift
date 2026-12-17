import Foundation

/// Wispr Flow, driven only through its public hands-free links.
@MainActor
public protocol WisprLink {
    var isRunning: Bool { get }
    func startHandsFree()
    func stopHandsFree()
}

/// The listening pill. For Wispr it also holds the text field Wispr pastes into; for Apple it never takes focus.
@MainActor
public protocol CapturePanel: AnyObject {
    /// On screen, not key.
    func show(_ listener: Listener)
    /// Brings Stardive forward with the field focused (Wispr only).
    func focus()
    var isKey: Bool { get }
    var text: String { get }
    func clearText()
    /// Off screen to the eye but still focused, so Wispr's paste after a cancel lands here and not in the user's app.
    func conceal()
    func hide()
}

@MainActor
public protocol FocusTracker {
    func front() -> Int32?
    /// Stardive is still the active app: the user hasn't clicked into another one meanwhile.
    var stardiveActive: Bool { get }
    func restore(_ pid: Int32)
}

/// Apple's on-device recognizer for one hold.
@MainActor
public protocol Transcriber: AnyObject {
    func start() throws
    func finish() async -> String
    func cancel()
}

/// One push-to-talk hold. Wispr types into Stardive's panel while Stardive holds focus; Apple's recognizer runs alongside
/// as the fallback. Each hold ends in one outcome, the pill leaves with it, and focus goes back to the app the user was in.
/// A newer hold, or a cancel, supersedes a hold still finishing: that one hands off nothing and leaves the pill alone.
/// A newer hold keeps its words, though: they lead the newer hold's message. A cancel drops them.
@MainActor
public final class PushToTalk {
    public struct Timing: Sendable {
        public var keyWait: Duration = .milliseconds(150)
        public var pasteDeadline: Duration = .seconds(3)
        public var settle: Duration = .milliseconds(250)
        /// The most a hold waits for Apple's transcript after key-up, whatever the recognizer does.
        public var finishCeiling: Duration = .seconds(3)
        public var poll: Duration = .milliseconds(50)

        public init() {}
    }

    public struct Heard: Sendable, Equatable {
        public let text: String
        public let listener: Listener

        public init(_ text: String, _ listener: Listener) {
            self.text = text
            self.listener = listener
        }
    }

    public enum Outcome: Sendable, Equatable {
        case heard(Heard)
        /// Neither engine heard words: "Didn't catch that."
        case nothing
        /// Cancelled, superseded by a newer hold, or no hold was running: nothing to say.
        case dropped

        public var heard: Heard? {
            if case .heard(let heard) = self { heard } else { nil }
        }
    }

    private let wispr: WisprLink
    private let panel: CapturePanel
    private let focus: FocusTracker
    private let apple: Transcriber
    private let engine: () -> VoiceEngine
    private let timing: Timing
    private let log: (String) -> Void

    /// The engine of the hold whose key is down.
    public private(set) var listener: Listener?
    /// Stardive's panel has keyboard focus, so Stardive's own input actions must wait.
    public private(set) var holdsFocus = false
    /// The newest hold; a cancel moves it on too, so anything still finishing for an older one is dropped.
    private var hold = 0
    private var endings = 0
    /// start-hands-free was sent and stop-hands-free not yet.
    private var wisprLive = false
    /// The hold whose key-up is being worked out, for a newer key-down to take its words.
    private var finishing: Finishing?
    /// Words of holds a newer key-down superseded, oldest first, to lead the next message.
    private var carried: [Carried] = []

    private struct Finishing {
        let token: Int
        let listener: Listener
        let apple: Task<String, Never>?
    }

    private struct Carried {
        /// What Wispr pasted for it (trimmed); Apple's transcript stands in when there is none.
        var wispr: String
        /// Wispr was stopped but may not have pasted all of it yet: what lands in the field before the next hold stops
        /// Wispr is still this hold's.
        var awaitingPaste: Bool
        let apple: Task<String, Never>?
    }

    /// From key-down until the user's words are in hand (and focus is back), Stardive's own input must wait: a spoken "stop"
    /// can't act before then.
    public var gatesInput: Bool { holdsFocus || listener != nil || endings > 0 }
    private var front: Int32?
    private var appleRunning = false
    private var release: Task<Void, Never>?

    public init(wispr: WisprLink, panel: CapturePanel, focus: FocusTracker, apple: Transcriber,
                engine: @escaping () -> VoiceEngine, timing: Timing = Timing(), log: @escaping (String) -> Void) {
        (self.wispr, self.panel, self.focus, self.apple) = (wispr, panel, focus, apple)
        (self.engine, self.timing, self.log) = (engine, timing, log)
    }

    /// Key down.
    @discardableResult
    public func begin() throws -> Listener {
        if let listener { return listener }
        let (chosen, reason) = VoiceChoice.choose(engine(), wisprRunning: wispr.isRunning)
        log("listening with \(chosen.rawValue): \(reason)")
        if endings > 0, let finishing, finishing.token == hold {
            if let words = carry(finishing) { carried.append(words) }
            log("pressed again while the last hold was finishing; its words lead this hold's message")
        }
        finishing = nil
        hold += 1
        release?.cancel()
        release = nil
        if chosen == .apple, holdsFocus { giveBackFocus() }

        switch chosen {
        case .wispr:
            if !holdsFocus { front = focus.front() }
            holdsFocus = true
            panel.show(.wispr)
            panel.clearText()
            panel.focus()
            wispr.startHandsFree()
            wisprLive = true
            do {
                try apple.start()
                appleRunning = true
            } catch {
                log("on-device fallback unavailable: \(error)")
            }
        case .apple:
            panel.show(.apple)
            do {
                try apple.start()
                appleRunning = true
            } catch {
                panel.hide()
                if !carried.isEmpty { log("hold failed to start; dropping the words it carried") }
                carried = []
                throw error
            }
        }
        listener = chosen
        return chosen
    }

    /// Key up: what the user said, from Wispr if it pasted in time, otherwise from Apple, after the words of any hold this one
    /// superseded. The pill is gone when this returns.
    public func end() async -> Outcome {
        guard let current = listener else { return .dropped }
        let token = hold
        listener = nil
        panel.conceal()  // Let go means off: the pill goes now, not after Wispr's paste.
        log("key up")
        endings += 1
        defer { endings -= 1 }
        let appleText = appleRunning ? Task { await apple.finish() } : nil
        appleRunning = false
        finishing = Finishing(token: token, listener: current, apple: appleText)
        let (said, heardBy) = await words(current, appleText, token)
        let earlier = await carriedWords()
        guard token == hold else { return .dropped }
        carried = []
        finishing = nil
        if holdsFocus { giveBackFocus() } else { panel.hide() }
        let text = [earlier, said].filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? .nothing : .heard(Heard(text, heardBy))
    }

    /// This hold's own words and who heard them; "" once superseded.
    private func words(_ current: Listener, _ appleText: Task<String, Never>?, _ token: Int) async -> (String, Listener) {
        guard current == .wispr else { return (await transcript(appleText), .apple) }
        await stopWisprIntoPanel(token)
        if let pasted = await settledPaste(until: ContinuousClock.now + timing.pasteDeadline, token) {
            appleText?.cancel()
            return (pasted, .wispr)
        }
        guard token == hold else { return ("", .wispr) }
        // The pill and focus go together: a hidden field that keeps focus swallows what the user types and later pulls the user
        // back. A Wispr paste after this isn't ours (it lands wherever the user is).
        log("no Wispr text within \(timing.pasteDeadline); using the on-device transcript")
        giveBackFocus()
        return (await transcript(appleText), .apple)
    }

    /// What a superseded hold leaves for the next message. Nil when Wispr was never stopped for it: Wispr is still
    /// listening, so the next hold's paste already has those words.
    private func carry(_ hold: Finishing) -> Carried? {
        guard hold.listener == .wispr else { return Carried(wispr: "", awaitingPaste: false, apple: hold.apple) }
        guard !wisprLive else { return nil }
        return Carried(wispr: pasted, awaitingPaste: true, apple: hold.apple)
    }

    private func carriedWords() async -> String {
        var parts: [String] = []
        for words in carried {
            let text = words.wispr.isEmpty ? await transcript(words.apple) : words.wispr
            if !text.isEmpty { parts.append(text) }
        }
        return parts.joined(separator: " ")
    }

    /// Stop or Esc Esc while held or still finishing: nothing is sent and the pill goes at once. Again while a cancelled
    /// hold still waits to swallow Wispr's paste: that wait ends and focus goes back now.
    public func cancel() {
        guard listener != nil || endings > 0 || holdsFocus else { return }
        let swallowing = listener == nil && endings == 0
        hold += 1
        listener = nil
        finishing = nil
        carried = []
        apple.cancel()
        appleRunning = false
        guard holdsFocus else {
            panel.hide()
            return
        }
        if swallowing {
            release?.cancel()
            release = nil
            if wisprLive {
                // A live Wispr would keep listening; stopping it here may let its paste land in the user's app.
                log("stopping Wispr outside the panel: cancelled again before it was key")
                wispr.stopHandsFree()
                wisprLive = false
            }
            log("cancelled again; focus goes back now")
            return giveBackFocus()
        }
        panel.conceal()
        let token = hold, stopWispr = wisprLive
        release?.cancel()
        release = Task {
            if stopWispr { await stopWisprIntoPanel(token) }
            await discardLatePaste(token)
        }
    }

    /// Resolves once focus is back where it was.
    public func released() async {
        await release?.value
    }

    private func stopWisprIntoPanel(_ token: Int) async {
        if await !waitFor(timing.keyWait, token, { self.panel.isKey }) {
            guard token == hold else { return }
            log("capture panel not focused after \(timing.keyWait); asking again")
            panel.focus()
            if await !waitFor(timing.keyWait, token, { self.panel.isKey }) {
                guard token == hold else { return }
                log("capture panel still not focused; stopping Wispr anyway")
            }
        }
        guard token == hold else { return }
        if let last = carried.indices.last, carried[last].awaitingPaste {
            // A superseded hold's paste that landed during this one: its words, not this hold's.
            let late = pasted
            if !late.isEmpty { carried[last].wispr = [carried[last].wispr, late].filter { !$0.isEmpty }.joined(separator: " ") }
        }
        for index in carried.indices { carried[index].awaitingPaste = false }
        panel.clearText()
        wispr.stopHandsFree()
        log("asked Wispr to stop (panel key: \(panel.isKey))")
        wisprLive = false
    }

    /// Apple's transcript, or "" once `finishCeiling` passes.
    private func transcript(_ task: Task<String, Never>?) async -> String {
        guard let task else { return "" }
        let first = FirstOf()
        let text = await withCheckedContinuation { continuation in
            first.continuation = continuation
            Task { first.resume(await task.value) }
            Task { [timing] in
                try? await Task.sleep(for: timing.finishCeiling)
                first.resume(nil)
            }
        }
        if text == nil { log("no transcript within \(timing.finishCeiling); closing the pill") }
        return text ?? ""
    }

    /// The panel's text once it stops changing; nil if nothing arrives by `deadline` or the hold is superseded.
    private func settledPaste(until deadline: ContinuousClock.Instant, _ token: Int) async -> String? {
        guard await waitFor(deadline - ContinuousClock.now, token, { !self.pasted.isEmpty }) else { return nil }
        log("Wispr text arrived")
        var last = pasted
        for _ in 0..<8 {
            try? await Task.sleep(for: timing.settle)
            if pasted == last { break }
            last = pasted
        }
        return token == hold ? last : nil
    }

    private var pasted: String { panel.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// After a cancel: keeps the hidden field focused until Wispr's paste (the words the user cancelled) lands there, not in
    /// the user's app, or `pasteDeadline` passes.
    private func discardLatePaste(_ token: Int) async {
        if let late = await settledPaste(until: ContinuousClock.now + timing.pasteDeadline, token) {
            log("discarded cancelled Wispr text (\(late.count) characters)")
        }
        guard !Task.isCancelled, token == hold else { return }
        giveBackFocus()
    }

    private func giveBackFocus() {
        panel.hide()
        if let front {
            if focus.stardiveActive { focus.restore(front) } else { log("focus left where the user put it: the user moved to another app") }
        }
        front = nil
        holdsFocus = false
    }

    /// False at the deadline, on cancellation, or once a newer hold or a cancel supersedes `token`.
    private func waitFor(_ limit: Duration, _ token: Int, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline, !Task.isCancelled, token == hold else { return false }
            try? await Task.sleep(for: timing.poll)
        }
        return token == hold
    }
}

/// Resumes a continuation with whichever answer comes first.
@MainActor
private final class FirstOf {
    var continuation: CheckedContinuation<String?, Never>?

    func resume(_ value: String?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
