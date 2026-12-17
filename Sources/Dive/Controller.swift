import AppKit
import Carbon
import DiveCore

/// Glue between the keys, the microphone, the claude session and the panel.
@MainActor
final class Controller: ObservableObject {
    enum Status: Equatable {
        case ready, listening, working, waitingForYou, stopped
    }

    @Published private(set) var isListening = false
    @Published private(set) var agentStatus: Status = .ready
    var status: Status { isListening ? .listening : agentStatus }
    @Published private(set) var conductor = Conductor() {
        didSet {
            if conductor.lifecycle.epoch != oldValue.lifecycle.epoch { drawings.clear() }
            if conductor.replies != oldValue.replies { scheduleReplyExpiry() }
        }
    }
    @Published private(set) var missingPermissions: [Permission] = Permission.missing

    var onNeedsAttention: () -> Void = {}

    private let options: SessionOptions
    private let voice: PushToTalk
    private let keys = KeyWatcher()
    private let drawings: DrawingOverlay
    private var session: AgentSession?
    private var generation = 0
    private var expiryTimer: Timer?
    private var replyTimer: Timer?
    private let log: (String) -> Void = { DiveLog.shared.write("app", $0) }

    init(options: SessionOptions, drawings: DrawingOverlay) {
        self.options = options
        self.drawings = drawings
        voice = PushToTalk(wispr: WisprApp(), panel: CaptureWindow(), focus: AppFocus(), apple: SpeechCapture(),
                           audioUsers: AudioProcesses.users, engine: { DiveConfig.load().voiceEngine },
                           log: { DiveLog.shared.write("voice", $0) })
        drawings.onSay = { [weak self] in self?.say($0) }
        drawings.inputPaused = { [weak self] in self?.voice.holdsFocus ?? false }
        drawings.saidHost = { [weak self] in self?.conductor.named(host: $0) ?? false }
        drawings.isLive = { [weak self] in self?.session != nil }
        keys.onTalkBegan = { [weak self] in self?.talkBegan() }
        keys.onTalkEnded = { [weak self] in Task { await self?.talkEnded() } }
        keys.onMouse = { [weak self] event in
            guard let self, conductor.physicalMouse(event) else { return }
            log("stopped by the user's mouse")
            stop()
        }
        keys.onPointerMoved = { [weak self] p in
            guard let self, conductor.replies.dismissed(byPointerAt: p) else { return }
            conductor.replies.pointerMoved(to: p)
        }
        keys.onDoubleEscape = { [weak self] in
            guard let self else { return }
            if isListening || conductor.lifecycle.isActive {
                stop()
            } else {
                drawings.clear()
                conductor.replies.clear()
            }
        }
    }

    func start() {
        keys.start()
        drawings.listen()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.expireQuietSession() }
        }
        log("launched fake=\(options.fakeFixture != nil)")
    }

    func refreshPermissions() {
        missingPermissions = Permission.missing
    }

    func stop() {
        voice.cancel()
        session?.stop()
        session = nil
        InputReset.releaseHeld()
        isListening = false
        agentStatus = .stopped
        conductor.stopped(pointer: NSEvent.globalPointer, at: Date())
        log("stop")
    }

    private func talkBegan() {
        refreshPermissions()
        guard missingPermissions.isEmpty else {
            onNeedsAttention()
            return
        }
        do {
            try voice.begin()
            isListening = true
        } catch {
            say("\(error)")
        }
    }

    private func talkEnded() async {
        guard isListening else { return }
        let heard = await voice.end()
        guard isListening else { return }
        isListening = false
        guard let heard else {
            say("Didn't catch that.")
            return
        }
        log("heard \(heard.text.count) characters via \(heard.listener.rawValue)")
        act(on: heard.text)
    }

    private func act(on heard: String) {
        switch conductor.heard(heard, at: Date()) {
        case .stop:
            log("spoken stop")
            stop()
        case .bareAnswer:
            say(Conductor.bareAnswerReply)
        case .startNew(let text):
            startSession(with: text)
        case .followUp(let text):
            agentStatus = .working
            do {
                guard let session else { throw DesktopError("no session") }
                try session.send(text)
                log("follow-up sent")
            } catch {
                log("follow-up failed: \(error)")
                session?.stop()
                session = nil
                conductor.sessionExited()
                act(on: heard)
            }
        }
    }

    private func startSession(with text: String) {
        session?.stop()
        agentStatus = .working
        generation += 1
        let id = generation
        do {
            let new = try SessionFactory.make(options: options, onEvent: { [weak self] event in
                Task { @MainActor in self?.handle(event, generation: id) }
            }, onExit: { [weak self] state in
                Task { @MainActor in self?.exited(state, generation: id) }
            })
            session = new
            try new.start()
            try new.send(text)
            log("task started pid=\(new.pid)")
        } catch {
            session = nil
            conductor.couldNotStart()
            agentStatus = .ready
            say("Couldn't start Claude: \(error)")
        }
    }

    private func handle(_ event: AgentEvent, generation id: Int) {
        guard id == generation, session != nil else { return }
        switch event {
        case .started(_, let tools, _):
            if tools.isEmpty { say("Dive's tools didn't load.") }
        case .toolCall, .toolResult:
            conductor.activity(at: Date())
        case .text(let text):
            conductor.activity(at: Date())
            say(text)
        case .finished(_, let result, _, _):
            logLength(conductor.finished(result, pointer: NSEvent.globalPointer, at: Date()))
            if case .awaitingReply = conductor.lifecycle.phase { agentStatus = .waitingForYou }
            log("task finished")
        }
    }

    private func exited(_ state: AgentSession.State, generation id: Int) {
        guard id == generation, let source = session else { return }
        session = nil
        InputReset.releaseHeld()
        conductor.sessionExited()
        if case .exited(let code) = state, code != 0 {
            let tail = source.stderrTail.split(separator: "\n").last.map(String.init) ?? ""
            say("Claude exited (\(code)). \(tail)")
        }
        if agentStatus != .stopped { agentStatus = .ready }
        log("session exited \(state)")
    }

    private func expireQuietSession() {
        conductor.secureInput(IsSecureEventInputEnabled(), pointer: NSEvent.globalPointer, at: Date())
        conductor.checkStall(pointer: NSEvent.globalPointer, at: Date())
        let expired = conductor.expireIfQuiet(at: Date())
        if agentStatus == .working, case .awaitingReply = conductor.lifecycle.phase { agentStatus = .waitingForYou }
        guard expired else { return }
        session?.stop()
        session = nil
        agentStatus = .ready
        log("session closed after quiet period")
    }

    private func say(_ text: String) {
        say(Bubble(text))
    }

    private func say(_ bubble: Bubble) {
        logLength(conductor.replies.say(bubble, pointer: NSEvent.globalPointer, at: Date()))
    }

    private func logLength(_ words: Int?) {
        if let words { log("reply too long: \(words) words, shown trimmed") }
    }

    private func scheduleReplyExpiry() {
        replyTimer?.invalidate()
        replyTimer = conductor.replies.nextExpiry.map { date in
            let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.conductor.replies.expire(at: Date()) }
            }
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }
}
