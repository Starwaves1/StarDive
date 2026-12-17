import CoreGraphics
import Foundation
import Testing
@testable import StardiveCore

@MainActor
final class FakePanel: CapturePanel {
    var events: [String] = []
    /// The pill is on screen (shown and not concealed).
    var visible = false
    var isKey = false
    var keyDelay: Duration? = .zero
    var text = ""
    var strays: [String] = []

    func show(_ listener: Listener) {
        events.append("show \(listener.rawValue)")
        visible = true
    }

    func focus() {
        events.append("focus")
        guard let keyDelay else { return }
        Task { @MainActor in
            try? await Task.sleep(for: keyDelay)
            self.isKey = true
        }
    }

    func clearText() { text = "" }

    func conceal() {
        events.append("conceal")
        visible = false
    }

    func hide() {
        events.append("hide")
        visible = false
        isKey = false
    }

    /// Wispr's paste lands wherever keyboard focus is.
    func paste(_ s: String) {
        if isKey { text += s } else { strays.append(s) }
    }
}

@MainActor
final class FakeWispr: WisprLink {
    var isRunning = true
    var calls: [String] = []
    var pastes: [String] = ["open safari"]
    var pasteDelay: Duration? = .milliseconds(80)
    let panel: FakePanel

    init(panel: FakePanel) { self.panel = panel }

    func startHandsFree() { calls.append("start") }

    func stopHandsFree() {
        calls.append(panel.isKey ? "stop into panel" : "stop elsewhere")
        guard let pasteDelay else { return }
        let pieces = pastes
        Task { @MainActor in
            try? await Task.sleep(for: pasteDelay)
            for piece in pieces {
                panel.paste(piece)
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }
}

@MainActor
final class FakeFocus: FocusTracker {
    var frontPID: Int32? = 42
    var restored: [Int32] = []
    /// False once the user clicked into another app.
    var stardiveActive = true
    func front() -> Int32? { frontPID }
    func restore(_ pid: Int32) { restored.append(pid) }
}

/// Like SpeechCapture: one recognizer, so starting a new hold resolves the previous hold's finish early, with what it
/// had heard so far.
@MainActor
final class FakeApple: Transcriber {
    var transcript = "open safari please"
    var failure: Error?
    var events: [String] = []
    var finishDelay: Duration = .zero
    private var waiting: CheckedContinuation<String, Never>?
    private var heardSoFar = ""
    private var finishes = 0

    func start() throws {
        if let failure { throw failure }
        resolve(heardSoFar)
        events.append("start")
    }

    func finish() async -> String {
        events.append("finish")
        let text = transcript
        heardSoFar = text
        finishes += 1
        let token = finishes
        return await withCheckedContinuation { continuation in
            waiting = continuation
            Task { @MainActor in
                try? await Task.sleep(for: finishDelay)
                if self.finishes == token { self.resolve(text) }
            }
        }
    }

    func cancel() {
        events.append("cancel")
        resolve("")
    }

    private func resolve(_ text: String) {
        waiting?.resume(returning: text)
        waiting = nil
    }
}

@MainActor
struct PushToTalkTests {
    let panel = FakePanel()
    let wispr: FakeWispr
    let focus = FakeFocus()
    let apple = FakeApple()
    var engine = VoiceEngine.auto
    let lines = LogSink()

    init() { wispr = FakeWispr(panel: panel) }

    var talk: PushToTalk {
        var timing = PushToTalk.Timing()
        timing.keyWait = .milliseconds(200)
        timing.pasteDeadline = .milliseconds(300)
        timing.settle = .milliseconds(40)
        timing.finishCeiling = .milliseconds(500)
        timing.poll = .milliseconds(5)
        let engine = engine
        return PushToTalk(wispr: wispr, panel: panel, focus: focus, apple: apple, engine: { engine }, timing: timing, log: lines.write)
    }

    @Test func wisprPasteIsTheInstructionAndFocusGoesBack() async throws {
        let talk = talk
        #expect(try talk.begin() == .wispr)
        #expect(talk.holdsFocus)
        #expect(panel.events == ["show Wispr", "focus"])
        #expect(apple.events == ["start"])
        let heard = await talk.end()
        #expect(heard == .heard(PushToTalk.Heard("open safari", .wispr)))
        #expect(wispr.calls == ["start", "stop into panel"])
        #expect(focus.restored == [42])
        #expect(!talk.holdsFocus)
        #expect(panel.events.last == "hide")
        #expect(!panel.visible)
        #expect(panel.strays.isEmpty)
    }

    @Test func pasteArrivingInPiecesIsSentOnceWhole() async throws {
        wispr.pastes = ["open ", "safari ", "and search"]
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari and search", .wispr)))
    }

    /// Key-up conceals the pill at once (let go means off). No paste by the deadline: focus goes back, and a Wispr
    /// paste later than that isn't Stardive's any more (it lands wherever the user is).
    @Test func noPasteByTheDeadlineGivesFocusBack() async throws {
        wispr.pasteDelay = .milliseconds(500)
        apple.finishDelay = .milliseconds(100)
        let talk = talk
        try talk.begin()
        let ending = Task { await talk.end() }
        #expect(await ending.value == .heard(PushToTalk.Heard("open safari please", .apple)))
        #expect(!talk.holdsFocus)
        #expect(focus.restored == [42])
        #expect(panel.events.firstIndex(of: "conceal")! < panel.events.lastIndex(of: "hide")!)
        #expect(!talk.gatesInput)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(panel.text.isEmpty)
        #expect(lines.lines.contains { $0.hasPrefix("no Wispr text within") })
    }

    @Test func noPasteFallsBackToAppleThenGivesFocusBack() async throws {
        wispr.pasteDelay = nil
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari please", .apple)))
        #expect(!panel.visible)
        #expect(focus.restored == [42])
        #expect(!talk.holdsFocus)
    }

    /// The user clicked into another app while Stardive held focus: the user isn't pulled back to the earlier one.
    @Test func focusStaysWhereHePutIt() async throws {
        wispr.pasteDelay = nil
        let talk = talk
        try talk.begin()
        focus.stardiveActive = false
        _ = await talk.end()
        #expect(focus.restored.isEmpty)
        #expect(!talk.holdsFocus)
        #expect(!panel.visible)
        #expect(lines.lines.contains { $0.hasPrefix("focus left where the user put it") })
    }

    @Test func nothingFromEitherIsNothing() async throws {
        wispr.pasteDelay = nil
        apple.transcript = ""
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == .nothing)
        #expect(!panel.visible)
    }

    @Test func wisprNotRunningUsesAppleWithoutTakingFocus() async throws {
        wispr.isRunning = false
        let talk = talk
        #expect(try talk.begin() == .apple)
        #expect(!talk.holdsFocus)
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari please", .apple)))
        #expect(wispr.calls.isEmpty)
        #expect(panel.events == ["show Apple", "conceal", "hide"])
        #expect(focus.restored.isEmpty)
        #expect(lines.lines.contains("listening with Apple: Wispr Flow isn't running"))
    }

    /// Another app's call (Discord) no longer matters for a hold: Wispr runs whenever it can.
    @Test func wisprIsUsedWheneverItRuns() throws {
        #expect(try talk.begin() == .wispr)
        #expect(lines.lines.contains("listening with Wispr: Wispr Flow is running"))
    }

    @Test func configChoosesTheEngine() throws {
        var forcedApple = PushToTalkTests()
        forcedApple.engine = .apple
        #expect(try forcedApple.talk.begin() == .apple)
        #expect(forcedApple.wispr.calls.isEmpty)
        #expect(!forcedApple.panel.events.contains("focus"))
        var forcedWispr = PushToTalkTests()
        forcedWispr.engine = .wispr
        #expect(try forcedWispr.talk.begin() == .wispr)
    }

    @Test func stopWaitsForThePanelToBeKey() async throws {
        panel.keyDelay = .milliseconds(120)
        let talk = talk
        try talk.begin()
        #expect(await talk.end().heard?.listener == .wispr)
        #expect(wispr.calls == ["start", "stop into panel"])
    }

    @Test func panelNeverKeyIsLoggedAndFallsBack() async throws {
        panel.keyDelay = nil
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari please", .apple)))
        #expect(panel.events.filter { $0 == "focus" }.count == 2)
        #expect(!panel.visible)
        #expect(lines.lines.contains("capture panel still not focused; stopping Wispr anyway"))
    }

    @Test func cancelStopsWisprIntoThePanelAndSendsNothing() async throws {
        let talk = talk
        try talk.begin()
        talk.cancel()
        #expect(apple.events == ["start", "cancel"])
        #expect(!panel.visible)
        await talk.released()
        #expect(wispr.calls == ["start", "stop into panel"])
        #expect(focus.restored == [42])
        #expect(panel.strays.isEmpty)
        #expect(await talk.end() == .dropped)
    }

    /// Pressing again while the last hold still waits for Wispr: Stardive is frontmost then, and the app the user came from
    /// is still the one to go back to.
    @Test func holdingAgainWhileFinishingKeepsTheOriginalApp() async throws {
        wispr.pasteDelay = nil
        let talk = talk
        try talk.begin()
        let first = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(50))
        focus.frontPID = 7
        wispr.pasteDelay = .milliseconds(50)
        try talk.begin()
        #expect(panel.visible)
        #expect(await talk.end().heard?.listener == .wispr)
        _ = await first.value
        #expect(focus.restored == [42])
    }

    @Test func inputStaysGatedUntilTheWordsAreInOnEitherPath() async throws {
        wispr.isRunning = false
        apple.finishDelay = .milliseconds(150)
        let talk = talk
        #expect(!talk.gatesInput)
        try talk.begin()
        #expect(talk.gatesInput)
        let ending = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(talk.gatesInput)
        _ = await ending.value
        #expect(!talk.gatesInput)

        wispr.isRunning = true
        wispr.pasteDelay = nil
        try talk.begin()
        let wisprEnding = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(talk.gatesInput)
        _ = await wisprEnding.value
        #expect(!talk.gatesInput)
    }

    @Test func appleFailingToStartHidesThePill() {
        wispr.isRunning = false
        apple.failure = DesktopError("no mic")
        let talk = talk
        #expect(throws: DesktopError.self) { try talk.begin() }
        #expect(panel.events == ["show Apple", "hide"])
        #expect(!panel.visible)
        #expect(talk.listener == nil)
    }

    /// The recognizer never answers: the pill still goes at the ceiling, and the user hears "Didn't catch that".
    @Test func aHungRecognizerCantKeepThePillUp() async throws {
        wispr.isRunning = false
        apple.finishDelay = .seconds(30)
        let talk = talk
        try talk.begin()
        let started = ContinuousClock.now
        #expect(await talk.end() == .nothing)
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(!panel.visible)
        #expect(lines.lines.contains { $0.hasPrefix("no transcript within") })
    }

    /// Holding again while the last hold is still finishing: the new hold owns the pill; the old one hands off
    /// nothing itself and doesn't hide the new pill. Its words lead the new hold's, in one message.
    @Test func aNewHoldWhileTheLastIsFinishingSendsBothAsOneMessage() async throws {
        wispr.isRunning = false
        apple.finishDelay = .milliseconds(200)
        let talk = talk
        try talk.begin()
        let first = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(30))
        apple.transcript = "and search for cats"
        try talk.begin()
        #expect(await first.value == .dropped)
        #expect(panel.visible)
        #expect(talk.listener == .apple)
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari please and search for cats", .apple)))
        #expect(!panel.visible)
        #expect(talk.listener == nil)
        #expect(!talk.gatesInput)
    }

    /// Wispr had pasted (still settling) when the user pressed again: that text leads the new hold's paste.
    @Test func aPastedHoldStillSettlingLeadsTheNextHold() async throws {
        let talk = talk
        try talk.begin()
        let first = Task { await talk.end() }
        while panel.text.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
        wispr.pastes = ["search for cats"]
        try talk.begin()
        #expect(await first.value == .dropped)
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari search for cats", .wispr)))
        #expect(focus.restored == [42])
    }

    /// Wispr was stopped but hadn't pasted when the user pressed again; its paste lands in the field during the new hold.
    /// It is the first hold's text, once, ahead of the new hold's: not the Apple fallback as well.
    @Test func aLateWisprPasteDuringTheNextHoldIsTheFirstHoldsTextOnce() async throws {
        wispr.pasteDelay = .milliseconds(100)
        let talk = talk
        try talk.begin()
        let first = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(wispr.calls == ["start", "stop into panel"])
        wispr.pastes = ["search for cats"]
        wispr.pasteDelay = .milliseconds(20)
        try talk.begin()
        try? await Task.sleep(for: .milliseconds(120))
        #expect(panel.text == "open safari")
        #expect(await first.value == .dropped)
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari search for cats", .wispr)))
        #expect(panel.strays.isEmpty)
    }

    /// The first hold's Wispr was never stopped (its panel wasn't key yet), so Wispr kept listening through the new
    /// hold and pastes both in one go: the first hold adds nothing of its own, or its words would come twice.
    @Test func wisprStillListeningCarriesTheFirstHoldItself() async throws {
        panel.keyDelay = .milliseconds(100)
        let talk = talk
        try talk.begin()
        let first = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(wispr.calls == ["start"])
        wispr.pastes = ["open safari and search for cats"]
        try talk.begin()
        #expect(await first.value == .dropped)
        #expect(await talk.end() == .heard(PushToTalk.Heard("open safari and search for cats", .wispr)))
    }

    /// A press that fails to start doesn't leave the first hold's words waiting to lead some later message.
    @Test func aHoldThatFailsToStartDropsCarriedWords() async throws {
        wispr.isRunning = false
        apple.finishDelay = .milliseconds(200)
        let talk = talk
        try talk.begin()
        let first = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(30))
        apple.failure = DesktopError("no mic")
        #expect(throws: DesktopError.self) { try talk.begin() }
        apple.failure = nil
        _ = await first.value
        apple.transcript = "and search for cats"
        apple.finishDelay = .zero
        try talk.begin()
        #expect(await talk.end() == .heard(PushToTalk.Heard("and search for cats", .apple)))
    }

    /// A cancel drops what earlier holds carried as well.
    @Test func cancelDropsCarriedWords() async throws {
        wispr.isRunning = false
        apple.finishDelay = .milliseconds(200)
        let talk = talk
        try talk.begin()
        let first = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(30))
        try talk.begin()
        talk.cancel()
        #expect(await first.value == .dropped)
        apple.transcript = "and search for cats"
        apple.finishDelay = .zero
        try talk.begin()
        #expect(await talk.end() == .heard(PushToTalk.Heard("and search for cats", .apple)))
    }

    /// Stop or Esc Esc after key-up, while the words are still coming: nothing is sent and the pill goes at once.
    @Test func cancelWhileFinishingDropsTheHold() async throws {
        wispr.isRunning = false
        apple.finishDelay = .milliseconds(200)
        let talk = talk
        try talk.begin()
        let ending = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(30))
        talk.cancel()
        #expect(!panel.visible)
        #expect(await ending.value == .dropped)
        #expect(!talk.gatesInput)
    }

    /// Stop or Esc Esc again while a cancelled Wispr hold still waits to swallow its paste: focus goes back at once.
    @Test func cancelAgainEndsTheSwallowAndGivesFocusBack() async throws {
        wispr.pasteDelay = nil
        let talk = talk
        try talk.begin()
        talk.cancel()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(wispr.calls == ["start", "stop into panel"])
        #expect(talk.holdsFocus)
        talk.cancel()
        #expect(!talk.holdsFocus)
        #expect(!talk.gatesInput)
        #expect(focus.restored == [42])
        await talk.released()
        #expect(focus.restored == [42])
    }

    /// The panel never became key, so Wispr is still listening: the second cancel stops it, then gives focus back.
    @Test func cancelAgainBeforeWisprWasStoppedStillStopsIt() async throws {
        panel.keyDelay = nil
        let talk = talk
        try talk.begin()
        talk.cancel()
        talk.cancel()
        #expect(wispr.calls == ["start", "stop elsewhere"])
        #expect(focus.restored == [42])
        #expect(!talk.holdsFocus)
        await talk.released()
        #expect(wispr.calls == ["start", "stop elsewhere"])
    }

    @Test func cancelWhileWisprIsFinishingHidesThePillAndSwallowsItsPaste() async throws {
        wispr.pasteDelay = .milliseconds(150)
        let talk = talk
        try talk.begin()
        let ending = Task { await talk.end() }
        try? await Task.sleep(for: .milliseconds(60))
        talk.cancel()
        #expect(!panel.visible)
        #expect(await ending.value == .dropped)
        await talk.released()
        #expect(!talk.holdsFocus)
        #expect(focus.restored == [42])
        #expect(panel.strays.isEmpty)
        #expect(wispr.calls == ["start", "stop into panel"])
    }
}

struct CallDetectorTests {
    let stardive: Int32 = 7

    func user(_ bundleID: String, input: Bool, output: Bool = false, pid: Int32 = 100) -> AudioUser {
        AudioUser(pid: pid, bundleID: bundleID, name: bundleID, input: input, output: output)
    }

    @Test func anotherAppOnTheMicIsACall() {
        #expect(CallDetector.call(among: [user("com.google.Chrome.helper", input: true)], stardivePID: stardive) != nil)
        #expect(CallDetector.call(among: [user("us.zoom.xos", input: true)], stardivePID: stardive) != nil)
        #expect(CallDetector.call(among: [user("", input: true)], stardivePID: stardive) != nil)
    }

    /// Discord playing a notification, a stream or a video isn't a call; holding the mic is.
    @Test func playingAudioAloneIsNotACall() {
        #expect(CallDetector.call(among: [user("com.hnc.Discord", input: false, output: true)], stardivePID: stardive) == nil)
        #expect(CallDetector.call(among: [user("com.apple.avconferenced", input: false, output: true)], stardivePID: stardive) == nil)
        #expect(CallDetector.call(among: [user("com.google.Chrome.helper", input: false, output: true)], stardivePID: stardive) == nil)
        #expect(CallDetector.call(among: [user("com.hnc.Discord", input: true, output: true)], stardivePID: stardive)?.bundleID == "com.hnc.Discord")
    }

    @Test func stardiveWisprAndSystemListenersAreIgnored() {
        let quiet = [
            user("dev.stardive.app", input: true, pid: stardive),
            user("com.electron.wispr-flow.helper", input: true),
            user("com.electron.wispr-flow.accessibility-mac-app", input: true),
            user("com.apple.replayd", input: true),
            user("com.apple.CoreSpeech", input: true),
            user("com.apple.Siri", input: true),
            user("app.zen-browser.zen", input: false, output: true),
            user("com.hnc.Discord", input: false, output: false),
        ]
        #expect(CallDetector.call(among: quiet, stardivePID: stardive) == nil)
        #expect(CallDetector.call(among: [], stardivePID: stardive) == nil)
    }

    @Test func choiceFollowsConfigAndWispr() {
        #expect(VoiceChoice.choose(.auto, wisprRunning: true).listener == .wispr)
        #expect(VoiceChoice.choose(.auto, wisprRunning: false).listener == .apple)
        #expect(VoiceChoice.choose(.wispr, wisprRunning: true).listener == .wispr)
        #expect(VoiceChoice.choose(.wispr, wisprRunning: false).listener == .apple)
        #expect(VoiceChoice.choose(.apple, wisprRunning: true).listener == .apple)
    }

    @Test func configParses() {
        #expect(StardiveConfig(parsing: "voice_engine = apple").voiceEngine == .apple)
        #expect(StardiveConfig(parsing: "# hi\nvoice_engine = \"Wispr\"  # forced\n").voiceEngine == .wispr)
        #expect(StardiveConfig(parsing: "voice_engine = banana").voiceEngine == .auto)
        #expect(StardiveConfig(parsing: "").voiceEngine == .auto)
        #expect(StardiveConfig.load(URL(fileURLWithPath: "/nonexistent/stardive.toml")) == StardiveConfig())
    }
}
