import CoreGraphics
import Foundation
import Testing
@testable import StardiveCore

@MainActor
final class FakePanel: CapturePanel {
    var events: [String] = []
    var isKey = false
    var keyDelay: Duration? = .zero
    var text = ""
    var strays: [String] = []

    func show(_ listener: Listener) { events.append("show \(listener.rawValue)") }

    func focus() {
        events.append("focus")
        guard let keyDelay else { return }
        Task { @MainActor in
            try? await Task.sleep(for: keyDelay)
            self.isKey = true
        }
    }

    func clearText() { text = "" }

    func hide() {
        events.append("hide")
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
        Task { @MainActor in
            try? await Task.sleep(for: pasteDelay)
            for piece in pastes {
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
    func front() -> Int32? { frontPID }
    func restore(_ pid: Int32) { restored.append(pid) }
}

@MainActor
final class FakeApple: Transcriber {
    var transcript = "open safari please"
    var failure: Error?
    var events: [String] = []

    func start() throws {
        if let failure { throw failure }
        events.append("start")
    }

    var finishDelay: Duration = .zero

    func finish() async -> String {
        events.append("finish")
        try? await Task.sleep(for: finishDelay)
        return transcript
    }

    func cancel() { events.append("cancel") }
}

@MainActor
struct PushToTalkTests {
    let panel = FakePanel()
    let wispr: FakeWispr
    let focus = FakeFocus()
    let apple = FakeApple()
    var users: [AudioUser] = []
    var engine = VoiceEngine.auto
    let lines = LogSink()

    init() { wispr = FakeWispr(panel: panel) }

    var talk: PushToTalk {
        var timing = PushToTalk.Timing()
        timing.keyWait = .milliseconds(200)
        timing.pasteDeadline = .milliseconds(300)
        timing.settle = .milliseconds(40)
        timing.grace = .milliseconds(400)
        timing.poll = .milliseconds(5)
        let (users, engine) = (users, engine)
        return PushToTalk(wispr: wispr, panel: panel, focus: focus, apple: apple, audioUsers: { users }, engine: { engine },
                          stardivePID: 7, timing: timing, log: lines.write)
    }

    @Test func wisprPasteIsTheInstructionAndFocusGoesBack() async throws {
        let talk = talk
        #expect(try talk.begin() == .wispr)
        #expect(talk.holdsFocus)
        #expect(panel.events == ["show Wispr", "focus"])
        #expect(apple.events == ["start"])
        let heard = await talk.end()
        #expect(heard == PushToTalk.Heard("open safari", .wispr))
        #expect(wispr.calls == ["start", "stop into panel"])
        #expect(focus.restored == [42])
        #expect(!talk.holdsFocus)
        #expect(panel.events.last == "hide")
        #expect(panel.strays.isEmpty)
    }

    @Test func pasteArrivingInPiecesIsSentOnceWhole() async throws {
        wispr.pastes = ["open ", "safari ", "and search"]
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == PushToTalk.Heard("open safari and search", .wispr))
    }

    @Test func latePasteIsSwallowedByThePanelAndAppleIsUsed() async throws {
        wispr.pasteDelay = .milliseconds(500)
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == PushToTalk.Heard("open safari please", .apple))
        #expect(talk.holdsFocus)
        #expect(focus.restored.isEmpty)
        await talk.released()
        #expect(!talk.holdsFocus)
        #expect(focus.restored == [42])
        #expect(panel.strays.isEmpty)
        #expect(lines.lines.contains { $0.contains("discarded late Wispr text (11 characters)") })
        #expect(!lines.lines.joined().contains("open safari"))
    }

    @Test func noPasteFallsBackToAppleThenGivesFocusBack() async throws {
        wispr.pasteDelay = nil
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == PushToTalk.Heard("open safari please", .apple))
        await talk.released()
        #expect(focus.restored == [42])
        #expect(lines.lines.contains { $0.hasPrefix("no Wispr text within") })
    }

    @Test func nothingFromEitherIsNil() async throws {
        wispr.pasteDelay = nil
        apple.transcript = ""
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == nil)
    }

    @Test func wisprNotRunningUsesAppleWithoutTakingFocus() async throws {
        wispr.isRunning = false
        let talk = talk
        #expect(try talk.begin() == .apple)
        #expect(!talk.holdsFocus)
        #expect(await talk.end() == PushToTalk.Heard("open safari please", .apple))
        #expect(wispr.calls.isEmpty)
        #expect(panel.events == ["show Apple", "hide"])
        #expect(focus.restored.isEmpty)
        #expect(lines.lines.contains("listening with Apple: Wispr Flow isn't running"))
    }

    @Test func inACallUsesApple() throws {
        var test = self
        test.users = [AudioUser(pid: 99, bundleID: "com.hnc.Discord", name: "Discord", input: true, output: true)]
        #expect(try test.talk.begin() == .apple)
        #expect(lines.lines.contains("listening with Apple: in a call (Discord)"))
    }

    @Test func configOverridesTheCallCheck() throws {
        var forcedWispr = self
        forcedWispr.users = [AudioUser(pid: 99, bundleID: "us.zoom.xos", name: "zoom.us", input: true)]
        forcedWispr.engine = .wispr
        #expect(try forcedWispr.talk.begin() == .wispr)
        var forcedApple = PushToTalkTests()
        forcedApple.engine = .apple
        #expect(try forcedApple.talk.begin() == .apple)
        #expect(forcedApple.wispr.calls.isEmpty)
    }

    @Test func stopWaitsForThePanelToBeKey() async throws {
        panel.keyDelay = .milliseconds(120)
        let talk = talk
        try talk.begin()
        #expect(await talk.end()?.listener == .wispr)
        #expect(wispr.calls == ["start", "stop into panel"])
    }

    @Test func panelNeverKeyIsLoggedAndFallsBack() async throws {
        panel.keyDelay = nil
        let talk = talk
        try talk.begin()
        #expect(await talk.end() == PushToTalk.Heard("open safari please", .apple))
        #expect(panel.events.filter { $0 == "focus" }.count == 2)
        #expect(lines.lines.contains("capture panel still not focused; stopping Wispr anyway"))
    }

    @Test func cancelStopsWisprIntoThePanelAndSendsNothing() async throws {
        let talk = talk
        try talk.begin()
        talk.cancel()
        #expect(apple.events == ["start", "cancel"])
        await talk.released()
        #expect(wispr.calls == ["start", "stop into panel"])
        #expect(focus.restored == [42])
        #expect(panel.strays.isEmpty)
        #expect(await talk.end() == nil)
    }

    @Test func holdingAgainDuringGraceKeepsTheOriginalApp() async throws {
        wispr.pasteDelay = nil
        let talk = talk
        try talk.begin()
        _ = await talk.end()
        focus.frontPID = 7
        wispr.pasteDelay = .milliseconds(50)
        try talk.begin()
        #expect(await talk.end()?.listener == .wispr)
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
        _ = await talk.end()
        #expect(talk.gatesInput)
        await talk.released()
        #expect(!talk.gatesInput)
    }

    @Test func appleFailingToStartHidesThePill() {
        wispr.isRunning = false
        apple.failure = DesktopError("no mic")
        let talk = talk
        #expect(throws: DesktopError.self) { try talk.begin() }
        #expect(panel.events == ["show Apple", "hide"])
        #expect(talk.listener == nil)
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

    @Test func callAppsCountEvenWhenOnlyPlayingAudio() {
        #expect(CallDetector.call(among: [user("com.hnc.Discord", input: false, output: true)], stardivePID: stardive)?.bundleID == "com.hnc.Discord")
        #expect(CallDetector.call(among: [user("com.apple.avconferenced", input: false, output: true)], stardivePID: stardive) != nil)
        #expect(CallDetector.call(among: [user("com.google.Chrome.helper", input: false, output: true)], stardivePID: stardive) == nil)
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

    @Test func choiceFollowsConfigWisprAndTheCall() {
        let discord = user("com.hnc.Discord", input: true)
        #expect(VoiceChoice.choose(.auto, wisprRunning: true, call: nil).listener == .wispr)
        #expect(VoiceChoice.choose(.auto, wisprRunning: true, call: discord).listener == .apple)
        #expect(VoiceChoice.choose(.auto, wisprRunning: false, call: nil).listener == .apple)
        #expect(VoiceChoice.choose(.wispr, wisprRunning: true, call: discord).listener == .wispr)
        #expect(VoiceChoice.choose(.wispr, wisprRunning: false, call: nil).listener == .apple)
        #expect(VoiceChoice.choose(.apple, wisprRunning: true, call: nil).listener == .apple)
    }

    @Test func configParses() {
        #expect(StardiveConfig(parsing: "voice_engine = apple").voiceEngine == .apple)
        #expect(StardiveConfig(parsing: "# hi\nvoice_engine = \"Wispr\"  # forced\n").voiceEngine == .wispr)
        #expect(StardiveConfig(parsing: "voice_engine = banana").voiceEngine == .auto)
        #expect(StardiveConfig(parsing: "").voiceEngine == .auto)
        #expect(StardiveConfig.load(URL(fileURLWithPath: "/nonexistent/stardive.toml")) == StardiveConfig())
    }
}
