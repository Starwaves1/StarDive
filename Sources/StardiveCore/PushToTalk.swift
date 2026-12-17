import Foundation

/// Wispr Flow, driven only through its public hands-free links.
@MainActor
public protocol WisprLink {
    var isRunning: Bool { get }
    func startHandsFree()
    func stopHandsFree()
}

/// Stardive's own text field that Wispr pastes into, shown as the listening pill.
@MainActor
public protocol CapturePanel: AnyObject {
    func show(_ listener: Listener)
    /// Brings Stardive forward with the field focused.
    func focus()
    var isKey: Bool { get }
    var text: String { get }
    func clearText()
    func hide()
}

@MainActor
public protocol FocusTracker {
    func front() -> Int32?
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
/// as the fallback. Exactly one text comes out, and focus goes back to the app the user was in.
@MainActor
public final class PushToTalk {
    public struct Timing: Sendable {
        public var keyWait: Duration = .seconds(1)
        public var pasteDeadline: Duration = .seconds(3)
        public var settle: Duration = .milliseconds(250)
        public var grace: Duration = .seconds(4)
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

    private let wispr: WisprLink
    private let panel: CapturePanel
    private let focus: FocusTracker
    private let apple: Transcriber
    private let audioUsers: () -> [AudioUser]
    private let engine: () -> VoiceEngine
    private let stardivePID: Int32
    private let timing: Timing
    private let log: (String) -> Void

    public private(set) var listener: Listener?
    /// Stardive's panel has keyboard focus, so Stardive's own input actions must wait.
    public private(set) var holdsFocus = false
    private var ending = false

    /// From key-down until the user's words are in hand (and focus is back), Stardive's own input must wait: a spoken "stop"
    /// can't act before then.
    public var gatesInput: Bool { holdsFocus || listener != nil || ending }
    private var front: Int32?
    private var appleRunning = false
    private var release: Task<Void, Never>?

    public init(wispr: WisprLink, panel: CapturePanel, focus: FocusTracker, apple: Transcriber,
                audioUsers: @escaping () -> [AudioUser], engine: @escaping () -> VoiceEngine,
                stardivePID: Int32 = getpid(), timing: Timing = Timing(), log: @escaping (String) -> Void) {
        (self.wispr, self.panel, self.focus, self.apple) = (wispr, panel, focus, apple)
        (self.audioUsers, self.engine, self.stardivePID, self.timing, self.log) = (audioUsers, engine, stardivePID, timing, log)
    }

    /// Key down.
    @discardableResult
    public func begin() throws -> Listener {
        if let listener { return listener }
        let call = CallDetector.call(among: audioUsers(), stardivePID: stardivePID)
        let (chosen, reason) = VoiceChoice.choose(engine(), wisprRunning: wispr.isRunning, call: call)
        log("listening with \(chosen.rawValue): \(reason)")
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
                throw error
            }
        }
        listener = chosen
        return chosen
    }

    /// Key up: what the user said, from Wispr if it pasted in time, otherwise from Apple.
    public func end() async -> Heard? {
        guard let current = listener else { return nil }
        ending = true
        defer { ending = false }
        listener = nil
        let appleText = appleRunning ? Task { await apple.finish() } : nil
        appleRunning = false

        guard current == .wispr else {
            let text = await appleText?.value ?? ""
            panel.hide()
            return text.isEmpty ? nil : Heard(text, .apple)
        }

        await stopWisprIntoPanel()
        if let pasted = await settledPaste(until: ContinuousClock.now + timing.pasteDeadline) {
            appleText?.cancel()
            giveBackFocus()
            return Heard(pasted, .wispr)
        }
        log("no Wispr text within \(timing.pasteDeadline); using the on-device transcript")
        let text = await appleText?.value ?? ""
        absorbLatePaste()
        return text.isEmpty ? nil : Heard(text, .apple)
    }

    /// Stop or Esc Esc while held: nothing is sent.
    public func cancel() {
        guard let current = listener else { return }
        listener = nil
        apple.cancel()
        appleRunning = false
        guard current == .wispr else {
            panel.hide()
            return
        }
        release = Task {
            await stopWisprIntoPanel()
            await discardLatePaste()
        }
    }

    /// Resolves once focus is back where it was.
    public func released() async {
        await release?.value
    }

    private func stopWisprIntoPanel() async {
        if await !waitFor(timing.keyWait, { self.panel.isKey }) {
            log("capture panel not focused after \(timing.keyWait); asking again")
            panel.focus()
            if await !waitFor(timing.keyWait, { self.panel.isKey }) { log("capture panel still not focused; stopping Wispr anyway") }
        }
        panel.clearText()
        wispr.stopHandsFree()
    }

    /// The panel's text once it stops changing; nil if nothing arrives by `deadline`.
    private func settledPaste(until deadline: ContinuousClock.Instant) async -> String? {
        guard await waitFor(deadline - ContinuousClock.now, { !self.pasted.isEmpty }) else { return nil }
        var last = pasted
        for _ in 0..<8 {
            try? await Task.sleep(for: timing.settle)
            if pasted == last { break }
            last = pasted
        }
        return last
    }

    private var pasted: String { panel.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Keeps the panel focused for a while so a late paste lands there, not in the user's app.
    private func absorbLatePaste() {
        release = Task { await discardLatePaste() }
    }

    private func discardLatePaste() async {
        if let late = await settledPaste(until: ContinuousClock.now + timing.grace) {
            log("discarded late Wispr text (\(late.count) characters)")
        }
        guard !Task.isCancelled else { return }
        giveBackFocus()
    }

    private func giveBackFocus() {
        panel.hide()
        if let front { focus.restore(front) }
        front = nil
        holdsFocus = false
    }

    private func waitFor(_ limit: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: timing.poll)
        }
        return true
    }
}
