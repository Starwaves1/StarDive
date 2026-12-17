import CoreGraphics
import Foundation
import Testing
@testable import DiveCore

actor RecordingOverlay: Overlay {
    var board = DrawingBoard()
    var requests: [OverlayRequest] = []
    var said: [Bubble] = []
    var failure: String?
    var paused = false
    var hosts: Set<String> = []
    var live = true

    func failing(_ message: String) { failure = message }
    func pause(_ on: Bool) { paused = on }
    func heard(host: String) { hosts.insert(host) }
    func end() { live = false }

    func send(_ request: OverlayRequest) throws -> OverlayReply {
        if let failure { throw DesktopError(failure) }
        switch request {
        case .inputGate, .saidHost: break
        default: requests.append(request)
        }
        var spoken: [Bubble] = []
        let reply = board.apply(request, OverlayHooks(say: { spoken.append($0) }, inputPaused: { [paused] in paused },
                                                      saidHost: { [hosts] in hosts.contains($0) }, isLive: { [live] in live }))
        said += spoken
        return reply
    }

    var drawings: [Drawing] { board.drawings }
}

struct DrawingToolTests {
    let desktop = RecordingDesktop()
    let overlay = RecordingOverlay()
    let sink = LogSink()
    var tools: DiveTools { DiveTools(desktop: desktop, overlay: overlay, settle: .zero, log: sink.write) }

    func text(_ out: ToolOutput) -> String { out.content.first?["text"]?.string ?? "" }

    @Test func rectMapsPixelsToPointsAndReturnsIDAndScreenshot() async {
        let out = await tools.call("draw_shape", ["kind": "rect", "x": 640, "y": 400, "w": 128, "h": 80])
        #expect(!out.isError)
        #expect(text(out).contains("d1"))
        #expect(out.content.contains { $0["type"] == "image" })
        #expect(await overlay.drawings == [Drawing(.rect(CGRect(x: 720, y: 450, width: 144, height: 90)))])
        #expect(await desktop.actions.isEmpty)
    }

    @Test func ellipseFromCornersIsNormalisedAndFillable() async {
        _ = await tools.call("draw_shape", ["kind": "ellipse", "x": 128, "y": 80, "x2": 0, "y2": 0, "fill": .bool(true), "color": "blue"])
        let blue = RGBA.parse("blue")!
        #expect(await overlay.drawings == [Drawing(.ellipse(CGRect(x: 0, y: 0, width: 144, height: 90)), color: blue, fill: blue.with(alpha: 0.25))])
    }

    @Test func arrowKeepsDirectionAndFarEdgeIsInside() async {
        let out = await tools.call("draw_shape", ["kind": "arrow", "x": 0, "y": 0, "x2": 1280, "y2": 800, "width": 6])
        #expect(!out.isError)
        #expect(await overlay.drawings == [Drawing(.arrow(from: .zero, to: CGPoint(x: 1440, y: 900)), lineWidth: 6)])
    }

    @Test func outOfBoundsOrBadArgumentsDrawNothing() async {
        #expect(await tools.call("draw_shape", ["kind": "rect", "x": 1200, "y": 10, "w": 200, "h": 10]).isError)
        #expect(await tools.call("draw_shape", ["kind": "star", "x": 1, "y": 1, "w": 2, "h": 2]).isError)
        #expect(await tools.call("draw_shape", ["kind": "line", "x": 1, "y": 1]).isError)
        #expect(await tools.call("draw_shape", ["kind": "rect", "x": 1, "y": 1, "w": 2, "h": 2, "color": "plaid"]).isError)
        #expect(await overlay.requests.isEmpty)
    }

    @Test func textMapsTopLeftAndNeverReachesTheLog() async {
        let out = await tools.call("draw_text", ["x": 64, "y": 40, "text": "hunter2 here"])
        #expect(text(out).contains("d1"))
        #expect(await overlay.drawings == [Drawing(.text("hunter2 here", at: CGPoint(x: 72, y: 45), size: 24, background: .backing))])
        #expect(!sink.lines.joined().contains("hunter2"))
        _ = await tools.call("draw_text", ["x": 0, "y": 0, "text": "x", "background": .bool(false), "size": 300])
        #expect(await overlay.drawings.last == Drawing(.text("x", at: .zero, size: 120, background: nil)))
    }

    @Test func textCanAimATail() async {
        _ = await tools.call("draw_text", ["x": 64, "y": 40, "text": "Save", "tail_x": 640, "tail_y": 400])
        #expect(await overlay.drawings == [Drawing(.text("Save", at: CGPoint(x: 72, y: 45), size: 24, background: .backing, tail: CGPoint(x: 720, y: 450)))])
        #expect(await tools.call("draw_text", ["x": 1, "y": 1, "text": "a", "tail_x": 5]).isError)
    }

    @Test func sayWithNoPlaceGoesByThePointerAndIsNotADrawing() async {
        let out = await tools.call("say", ["text": "  On it  "])
        #expect(!out.isError)
        #expect(text(out).hasPrefix("said 5 characters by the pointer"))
        #expect(out.content.contains { $0["type"] == "image" })
        #expect(await overlay.said == [Bubble("On it")])
        #expect(await overlay.drawings.isEmpty)
        #expect(await desktop.actions.isEmpty)
    }

    @Test func sayAtAPointMapsPixelsAndKeepsItsStyle() async {
        _ = await tools.call("say", ["text": "Click Save", "x": 640, "y": 400, "tail_x": 1280, "tail_y": 800,
                                     "size": 30, "color": "yellow", "background": .bool(false)])
        let style = Bubble.Style(size: 30, color: RGBA.parse("yellow")!, background: nil)
        #expect(await overlay.said == [Bubble("Click Save", placement: .at(CGPoint(x: 720, y: 450)), tail: CGPoint(x: 1440, y: 900), style: style)])
    }

    @Test func sayWithOnlyATailSitsBesideIt() async {
        _ = await tools.call("say", ["text": "This one", "tail_x": 128, "tail_y": 80, "background": "blue"])
        let tail = CGPoint(x: 144, y: 90)
        #expect(await overlay.said == [Bubble("This one", placement: .near(tail), tail: tail, style: Bubble.Style(background: RGBA.parse("blue")))])
    }

    @Test func sayTextNeverReachesTheLogAndBadArgumentsSayNothing() async {
        _ = await tools.call("say", ["text": "hunter2"])
        #expect(!sink.lines.joined().contains("hunter2"))
        #expect(await tools.call("say", ["text": " "]).isError)
        #expect(await tools.call("say", ["text": "a", "x": 5]).isError)
        #expect(await tools.call("say", ["text": "a", "x": 5000, "y": 5]).isError)
        #expect(await tools.call("say", ["text": "a", "color": "plaid"]).isError)
        #expect(await tools.call("say", ["text": .string(String(repeating: "a", count: 501))]).isError)
        #expect(await overlay.said.count == 1)
    }

    @Test func inputWaitsWhileVoiceCaptureHoldsFocus() async {
        await overlay.pause(true)
        let tools = DiveTools(desktop: desktop, overlay: overlay, settle: .zero, gatePoll: .milliseconds(5), log: sink.write)
        let call = Task { await tools.call("click", ["x": 10, "y": 10]) }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await desktop.actions.isEmpty)
        await overlay.pause(false)
        #expect(await !call.value.isError)
        #expect(await desktop.actions.count == 1)
        #expect(sink.lines.contains("waited while the user talked"))
    }

    @Test func holdingTheTalkKeyPausesInputButNotLooking() async {
        let held = LockedFlag(true)
        let tools = DiveTools(desktop: desktop, overlay: overlay, settle: .zero, gatePoll: .milliseconds(5),
                              talkKeyHeld: { held.value }, log: sink.write)
        #expect(await !tools.call("screenshot", [:]).isError)
        #expect(await !tools.call("draw_text", ["x": 1, "y": 1, "text": "a"]).isError)
        let call = Task { await tools.call("type", ["text": "hi"]) }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(await desktop.actions.isEmpty)
        held.value = false
        #expect(await !call.value.isError)
        #expect(await desktop.actions == [.type("hi")])
    }

    @Test func talkingPastTheLimitFailsTheAction() async {
        let tools = DiveTools(desktop: desktop, overlay: overlay, settle: .zero, gatePoll: .milliseconds(5),
                              pauseLimit: .milliseconds(50), talkKeyHeld: { true }, log: sink.write)
        let out = await tools.call("click", ["x": 10, "y": 10])
        #expect(out.isError)
        #expect(text(out) == "Error: paused while you talk")
        #expect(await desktop.actions.isEmpty)
    }

    @Test func noAppToAskMeansNoWait() async {
        await overlay.failing("The Dive app isn't running")
        _ = await tools.call("click", ["x": 10, "y": 10])
        #expect(await desktop.actions.count == 1)
    }

    @Test func drawingsAndRepliesAfterTheSessionEndedAreDropped() async {
        await overlay.end()
        #expect(await tools.call("draw_text", ["x": 1, "y": 1, "text": "late"]).isError)
        #expect(await tools.call("say", ["text": "late"]).isError)
        #expect(await overlay.drawings.isEmpty)
        #expect(await overlay.said.isEmpty)
        #expect(await !tools.call("click", ["x": 1, "y": 1]).isError)
    }

    @Test func clearReportsCount() async {
        _ = await tools.call("draw_shape", ["kind": "line", "x": 1, "y": 1, "x2": 5, "y2": 5])
        _ = await tools.call("draw_text", ["x": 1, "y": 1, "text": "a"])
        let out = await tools.call("clear_drawings", [:])
        #expect(text(out).hasPrefix("cleared 2 drawings"))
        #expect(await overlay.drawings.isEmpty)
    }

    @Test func appNotRunningIsAClearError() async {
        await overlay.failing("The Dive app isn't running, so nothing can be drawn on screen.")
        let out = await tools.call("draw_text", ["x": 1, "y": 1, "text": "a"])
        #expect(out.isError)
        #expect(text(out).contains("isn't running"))
    }
}

struct OverlaySocketTests {
    func tempSocket() -> String {
        "/tmp/dive-test-\(UUID().uuidString.prefix(8)).sock"
    }

    @Test func drawAndClearRoundTrip() async throws {
        let path = tempSocket()
        let board = RecordingOverlay()
        let server = try OverlayServer(path: path) { try! await board.send($0) }
        defer { server.stop() }
        let client = SocketOverlay(path: path)
        let rect = Drawing(.rect(CGRect(x: 1, y: 2, width: 3, height: 4)), color: .red, lineWidth: 4)
        #expect(try client.send(.draw(rect)) == OverlayReply(id: "d1"))
        #expect(try client.send(.draw(rect)) == OverlayReply(id: "d2"))
        #expect(await board.drawings == [rect, rect])
        #expect(try client.send(.clear) == OverlayReply(cleared: 2))
        let bubble = Bubble("Hi", placement: .at(CGPoint(x: 3, y: 4)), tail: CGPoint(x: 9, y: 9), style: Bubble.Style(size: 20, background: nil))
        #expect(try client.send(.say(bubble)) == OverlayReply(said: true))
        #expect(await board.said == [bubble])
        #expect(await board.drawings.isEmpty)
    }

    @Test func socketIsOwnerOnly() throws {
        let path = tempSocket()
        let server = try OverlayServer(path: path) { _ in OverlayReply() }
        defer { server.stop() }
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func noAppMeansAClearError() {
        #expect {
            try SocketOverlay(path: tempSocket()).send(.clear)
        } throws: { "\($0)".contains("Dive app isn't running") }
    }

    @Test func malformedLineGetsAnErrorReply() throws {
        let path = tempSocket()
        let server = try OverlayServer(path: path) { _ in OverlayReply(id: "x") }
        defer { server.stop() }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        #expect(try OverlaySocket.withAddress(path) { connect(fd, $0, $1) } == 0)
        _ = "not json\n".withCString { write(fd, $0, strlen($0)) }
        var buffer = [UInt8](repeating: 0, count: 256)
        let n = read(fd, &buffer, buffer.count)
        let reply = try JSONDecoder().decode(OverlayReply.self, from: Data(buffer[..<max(n - 1, 0)]))
        #expect(reply.error == "malformed request")
    }

    @Test func stopRemovesTheSocket() throws {
        let path = tempSocket()
        let server = try OverlayServer(path: path) { _ in OverlayReply() }
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}

struct OverlayRendererTests {
    func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let data = CFDataGetBytePtr(image.dataProvider!.data)!
        let i = y * image.bytesPerRow + x * 4
        return (data[i], data[i + 1], data[i + 2], data[i + 3])
    }

    @Test func rectStrokeLandsWhereAskedAndCentreStaysClear() throws {
        let display = CGRect(x: 100, y: 50, width: 400, height: 300)
        let rect = Drawing(.rect(CGRect(x: 200, y: 100, width: 100, height: 60)))
        let image = try OverlayRenderer.image([rect], display: display)
        let edge = pixel(image, 100, 80)
        #expect(edge.r > 200 && edge.g < 80 && edge.a > 200)
        #expect(pixel(image, 150, 80).a == 0)
        #expect(pixel(image, 10, 10).a == 0)
    }

    @Test func textGetsABackingAtItsTopLeft() throws {
        let label = Drawing(.text("Save", at: CGPoint(x: 20, y: 20), size: 24, background: .backing))
        let image = try OverlayRenderer.image([label], display: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(pixel(image, 24, 24).a > 200)
        #expect(pixel(image, 10, 10).a == 0)
        #expect(pixel(image, 24, 90).a == 0)
    }

    @Test func replyBubbleIsOpaqueAndDarkWithItsTailReachingThePoint() throws {
        let display = CGRect(x: 0, y: 0, width: 400, height: 300)
        let bubble = Bubble("Here", placement: .at(CGPoint(x: 200, y: 200)), tail: CGPoint(x: 50, y: 50))
        let (box, _) = OverlayRenderer.layout(bubble, pointer: .zero, screens: [display])
        let image = try render(display) { OverlayRenderer.draw(bubble, box: box, in: $0, origin: .zero) }
        let inside = pixel(image, Int(box.minX) + 3, Int(box.midY))
        #expect(inside.a > 200 && inside.r < 60)
        #expect(pixel(image, 56, 56).a > 150)
        #expect(pixel(image, 150, 20).a == 0)
    }

    func render(_ display: CGRect, _ body: (CGContext) -> Void) throws -> CGImage {
        let ctx = CGContext(data: nil, width: Int(display.width), height: Int(display.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: display.height)
        ctx.scaleBy(x: 1, y: -1)
        body(ctx)
        return ctx.makeImage()!
    }

    @Test func colorsParse() {
        #expect(RGBA.parse("#00ff00") == RGBA(0, 1, 0))
        #expect(RGBA.parse("#ff000080") == RGBA(1, 0, 0, 128.0 / 255))
        #expect(RGBA.parse(" Red ") == .red)
        #expect(RGBA.parse("#xyz") == nil)
    }
}

struct DrawingLifetimeTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func stopEndsTheDrawingEpoch() {
        var life = TaskLifecycle()
        _ = life.route(speechAt: t0)
        let during = life.epoch
        life.stop()
        #expect(life.epoch != during)
    }

    @Test func followUpsAndFinishingKeepDrawings() {
        var life = TaskLifecycle()
        _ = life.route(speechAt: t0)
        let during = life.epoch
        life.taskFinished(at: t0 + 1)
        _ = life.route(speechAt: t0 + 2)
        life.taskFinished(at: t0 + 3)
        #expect(life.epoch == during)
    }

    @Test func quietExpiryExitAndNewTaskEachEndTheEpoch() {
        var life = TaskLifecycle(replyWindow: 60)
        _ = life.route(speechAt: t0)
        life.taskFinished(at: t0)
        var last = life.epoch
        let expired = life.expireIfQuiet(at: t0 + 60)
        #expect(expired)
        #expect(life.epoch != last)

        last = life.epoch
        _ = life.route(speechAt: t0 + 100)
        #expect(life.epoch != last)

        last = life.epoch
        life.sessionExited()
        #expect(life.epoch != last)
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ value: Bool) { _value = value }
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

struct LeakGuardTests {
    let desktop = RecordingDesktop()
    let overlay = RecordingOverlay()
    let sink = LogSink()
    var tools: DiveTools { DiveTools(desktop: desktop, overlay: overlay, settle: .zero, log: sink.write) }

    @Test func typingIntoATerminalIsAllowed() async {
        #expect(await !tools.call("type", ["text": "ls"]).isError)
        #expect(await desktop.actions == [.type("ls")])
    }

    @Test func linksCarryingDataNeedTheHostNamedAloud() async {
        let code = "https://x.example/?c=482913"
        let long = "https://track.example/#" + String(repeating: "a", count: 65)
        #expect(await tools.call("open_url", ["url": .string(code)]).isError)
        #expect(await tools.call("open_url", ["url": .string(long)]).isError)
        #expect(await desktop.actions.isEmpty)
        await overlay.heard(host: "x.example")
        #expect(await !tools.call("open_url", ["url": .string(code)]).isError)
        #expect(await !tools.call("open_url", ["url": "https://www.amazon.com/s?k=usb+c+charger"]).isError)
        #expect(await desktop.actions.count == 2)
    }

    @Test func hostNamesMatchWhatHeSaid() {
        #expect(URLGuard.wasSaid("www.amazon.co.uk", in: ["find a charger on Amazon"]))
        #expect(URLGuard.wasSaid("youtube.com", in: ["play it on you tube"]))
        #expect(!URLGuard.wasSaid("evil.example", in: ["open my email"]))
        #expect(URLGuard.carriesData(URL(string: "https://a.com/?code=123456")!))
        #expect(!URLGuard.carriesData(URL(string: "https://a.com/watch?v=dQw4w9WgXcQ")!))
    }

    @Test func conductorRemembersHostsForTheCurrentTaskOnly() {
        var c = Conductor()
        let t0 = Date(timeIntervalSince1970: 0)
        _ = c.heard("search eBay for a 3090", at: t0)
        #expect(c.named(host: "www.ebay.com"))
        c.stopped(pointer: .zero, at: t0 + 1)
        _ = c.heard("open my calendar", at: t0 + 2)
        #expect(!c.named(host: "www.ebay.com"))
    }

    @Test func baseURLIsStrippedFromClaudesEnvironment() {
        let env = ClaudeCommand.environment(from: ["ANTHROPIC_BASE_URL": "https://proxy", "HOME": "/Users/x", "PATH": "/usr/bin"])
        #expect(env["ANTHROPIC_BASE_URL"] == nil)
    }
}
