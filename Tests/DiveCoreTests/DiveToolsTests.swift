import CoreGraphics
import Foundation
import Testing
@testable import DiveCore

actor RecordingDesktop: Desktop {
    enum Action: Equatable {
        case click(CGPoint, MouseButton, Int), type(String), key(KeyCombo), scroll(CGPoint, Int, Int)
        case drag(CGPoint, CGPoint), openApp(String), openURL(URL)
    }
    var actions: [Action] = []
    let g = ScreenGeometry(display: CGRect(x: 0, y: 0, width: 1440, height: 900))

    func geometry() -> ScreenGeometry { g }
    func screenshot() -> Screenshot { Screenshot(jpeg: Data([0xFF, 0xD8]), geometry: g) }
    func click(at point: CGPoint, button: MouseButton, count: Int) { actions.append(.click(point, button, count)) }
    func type(_ text: String) { actions.append(.type(text)) }
    func key(_ combo: KeyCombo) { actions.append(.key(combo)) }
    func scroll(at point: CGPoint, dx: Int, dy: Int) { actions.append(.scroll(point, dx, dy)) }
    func drag(from start: CGPoint, to end: CGPoint) { actions.append(.drag(start, end)) }
    func openApp(_ name: String) { actions.append(.openApp(name)) }
    func openURL(_ url: URL) { actions.append(.openURL(url)) }
}

final class LogSink: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = []
    func write(_ s: String) { lock.withLock { _lines.append(s) } }
    var lines: [String] { lock.withLock { _lines } }
}

struct DiveToolsTests {
    let desktop = RecordingDesktop()
    let sink = LogSink()
    let overlay = RecordingOverlay()
    var tools: DiveTools { DiveTools(desktop: desktop, overlay: overlay, settle: .zero, log: sink.write) }

    @Test func clickMapsScreenshotPixelsToPointsAndReturnsScreenshot() async {
        let out = await tools.call("click", ["x": 640, "y": 400, "count": 2])
        #expect(!out.isError)
        #expect(await desktop.actions == [.click(CGPoint(x: 720, y: 450), .left, 2)])
        #expect(out.content.contains { $0["type"] == "image" && $0["mimeType"] == "image/jpeg" })
    }

    @Test func outOfBoundsClickDoesNothing() async {
        let out = await tools.call("click", ["x": 1280, "y": 10])
        #expect(out.isError)
        #expect(await desktop.actions.isEmpty)
    }

    @Test func typedTextNeverReachesTheLog() async {
        _ = await tools.call("type", ["text": "hunter2 secret"])
        #expect(await desktop.actions == [.type("hunter2 secret")])
        #expect(!sink.lines.joined().contains("hunter2"))
        #expect(sink.lines.contains("typed 14 characters"))
    }

    @Test func keyCombosAreParsed() async {
        _ = await tools.call("key", ["combo": "cmd+s"])
        let bad = await tools.call("key", ["combo": "cmd+banana"])
        #expect(bad.isError)
        #expect(await desktop.actions == [.key(KeyCombo(keyCode: 1, flags: .maskCommand))])
    }

    @Test func scrollAndDragMapCoordinates() async {
        _ = await tools.call("scroll", ["x": 640, "y": 400, "direction": "down", "amount": 3])
        _ = await tools.call("drag", ["from_x": 0, "from_y": 0, "to_x": 128, "to_y": 80])
        #expect(await desktop.actions == [
            .scroll(CGPoint(x: 720, y: 450), 0, -3),
            .drag(.zero, CGPoint(x: 144, y: 90)),
        ])
    }

    @Test func openURLOnlyAllowsWebURLs() async {
        #expect(await tools.call("open_url", ["url": "file:///etc/passwd"]).isError)
        #expect(await tools.call("open_url", ["url": "javascript:alert(1)"]).isError)
        #expect(!(await tools.call("open_url", ["url": "https://example.com/a"]).isError))
        #expect(await desktop.actions == [.openURL(URL(string: "https://example.com/a")!)])
    }

    @Test func unknownToolIsAnError() async {
        #expect(await tools.call("rm_rf", [:]).isError)
    }
}

struct MCPServerTests {
    let server = MCPServer(tools: DiveTools(desktop: RecordingDesktop(), overlay: RecordingOverlay(), settle: .zero, log: { _ in }))

    func decode(_ data: Data?) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: try #require(data))
    }

    @Test func initializeEchoesProtocolVersion() async throws {
        let r = try decode(await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#))
        #expect(r["id"] == 1)
        #expect(r["result"]?["protocolVersion"] == "2025-03-26")
        #expect(r["result"]?["capabilities"]?["tools"] != nil)
    }

    @Test func notificationsGetNoReply() async {
        #expect(await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func listsAndCallsTools() async throws {
        let list = try decode(await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let names = list["result"]?["tools"]?.array?.compactMap { $0["name"]?.string }
        #expect(names == ["screenshot", "click", "type", "key", "scroll", "drag", "open_app", "open_url", "wait",
                          "draw_shape", "draw_text", "say", "clear_drawings"])
        let call = try decode(await server.handle(#"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"key","arguments":{"combo":"return"}}}"#))
        #expect(call["id"] == "a")
        #expect(call["result"]?["isError"] == .bool(false))
    }

    @Test func unknownMethodIsJSONRPCError() async throws {
        let r = try decode(await server.handle(#"{"jsonrpc":"2.0","id":3,"method":"resources/list"}"#))
        #expect(r["error"]?["code"] == -32601)
    }
}

struct FakeDesktopTests {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../fixtures/textedit").standardized

    @Test func advancesOnlyOnMatchingActions() async throws {
        let fake = try FakeDesktop(path: fixture, actionLog: nil)
        await fake.type("too early")
        #expect(await fake.frameIndex == 0)
        await fake.openApp("textedit")
        #expect(await fake.frameIndex == 1)
        await fake.type("hello")
        await fake.key(try KeyCombo.parse("cmd+s"))
        await fake.type("greeting")
        #expect(await fake.frameIndex == 4)
        await fake.click(at: CGPoint(x: 830, y: 310), button: .left, count: 1)
        #expect(await fake.frameIndex == 4)
        await fake.click(at: CGPoint(x: 910, y: 310), button: .left, count: 1)
        #expect(await fake.frameIndex == 5)
        let shot = try await fake.screenshot()
        #expect(shot.geometry.imageWidth == 1280)
        #expect(shot.jpeg.starts(with: [0xFF, 0xD8]))
    }
}
