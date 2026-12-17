import CoreGraphics
import Foundation

public struct ToolOutput: Sendable, Equatable {
    public var content: [JSONValue]
    public var isError: Bool

    public var json: JSONValue {
        .object(["content": .array(content), "isError": .bool(isError)])
    }
}

/// The MCP tool surface: argument validation, pixel→point mapping, and a fresh screenshot after every action.
public struct DiveTools: Sendable {
    let desktop: any Desktop
    let overlay: any Overlay
    let settle: Duration
    let gatePoll: Duration
    let pauseLimit: Duration
    let talkKeyHeld: @Sendable () -> Bool
    let log: @Sendable (String) -> Void

    static let inputTools: Set<String> = ["click", "type", "key", "scroll", "drag", "open_app", "open_url"]

    public init(desktop: any Desktop, overlay: any Overlay, settle: Duration = .milliseconds(400),
                gatePoll: Duration = .milliseconds(100), pauseLimit: Duration = .seconds(10),
                talkKeyHeld: @escaping @Sendable () -> Bool = { false }, log: @escaping @Sendable (String) -> Void) {
        self.desktop = desktop
        self.overlay = overlay
        self.settle = settle
        self.gatePoll = gatePoll
        self.pauseLimit = pauseLimit
        self.talkKeyHeld = talkKeyHeld
        self.log = log
    }

    public static let definitions: [JSONValue] = [
        tool("screenshot", "Capture the main display. Coordinates for other tools are pixels in this image.", [:], []),
        tool("click", "Click at a point in screenshot pixels.", [
            "x": number("x in screenshot pixels"),
            "y": number("y in screenshot pixels"),
            "button": .object(["type": "string", "enum": ["left", "right", "middle"]]),
            "count": .object(["type": "integer", "minimum": 1, "maximum": 3, "description": "2 for double-click"]),
        ], ["x", "y"]),
        tool("type", "Type text into the focused field.", ["text": .object(["type": "string"])], ["text"]),
        tool("key", "Press a key or shortcut, e.g. \"return\", \"esc\", \"cmd+s\", \"cmd+shift+t\", \"down\".",
             ["combo": .object(["type": "string"])], ["combo"]),
        tool("scroll", "Scroll at a point.", [
            "x": number("x in screenshot pixels"),
            "y": number("y in screenshot pixels"),
            "direction": .object(["type": "string", "enum": ["up", "down", "left", "right"]]),
            "amount": .object(["type": "integer", "minimum": 1, "maximum": 30, "description": "lines, default 5"]),
        ], ["x", "y", "direction"]),
        tool("drag", "Press at one point, move to another, release.", [
            "from_x": number("start x"), "from_y": number("start y"),
            "to_x": number("end x"), "to_y": number("end y"),
        ], ["from_x", "from_y", "to_x", "to_y"]),
        tool("open_app", "Open or bring forward an app by name, e.g. \"TextEdit\".",
             ["name": .object(["type": "string"])], ["name"]),
        tool("open_url", "Open an http(s) URL in the default browser.", ["url": .object(["type": "string"])], ["url"]),
        tool("wait", "Wait for the screen to settle, then take a screenshot.",
             ["ms": .object(["type": "integer", "minimum": 100, "maximum": 10000])], ["ms"]),
        tool("draw_shape", "Draw on top of the screen to show the user something. Stays until clear_drawings or the task ends; never blocks clicks. Returns an id.", [
            "kind": .object(["type": "string", "enum": ["rect", "ellipse", "line", "arrow"]]),
            "x": number("start x in screenshot pixels"), "y": number("start y in screenshot pixels"),
            "w": number("width in pixels (rect, ellipse), or give x2/y2"), "h": number("height in pixels"),
            "x2": number("end x (line, arrow: the arrowhead)"), "y2": number("end y"),
            "color": .object(["type": "string", "description": "name (red, green, blue, yellow, orange, purple, pink, white, black, gray) or #rrggbb[aa]; default red"]),
            "width": .object(["type": "number", "minimum": 1, "maximum": 30, "description": "stroke in points, default 4"]),
            "fill": .object(["type": ["boolean", "string"], "description": "true for a light fill in the stroke color, or a color"]),
        ], ["kind", "x", "y"]),
        tool("draw_text", "Write a label on top of the screen that stays like a drawing. (x, y) is its top-left corner. Returns an id.", [
            "x": number("x in screenshot pixels"), "y": number("y in screenshot pixels"),
            "text": .object(["type": "string"]),
            "size": .object(["type": "number", "minimum": 8, "maximum": 120, "description": "font size in points, default 24"]),
            "color": .object(["type": "string", "description": "text color, default red"]),
            "background": .object(["type": ["boolean", "string"], "description": "backing color, or false for none; default translucent white"]),
            "tail_x": number("optional: x the label's pointer tail aims at"), "tail_y": number("tail y"),
        ], ["x", "y", "text"]),
        tool("say", "Show the user a short reply in a bubble, wherever it helps. With no x/y it goes beside the mouse pointer (or beside tail_x/tail_y when given). Fades after a reading time; a newer reply replaces it; questions stay until answered. Your plain text replies already show by the pointer, so use this to place words somewhere else.", [
            "text": .object(["type": "string"]),
            "x": number("optional: bubble's top-left x in screenshot pixels"), "y": number("bubble's top-left y"),
            "tail_x": number("optional: x the bubble's pointer tail aims at"), "tail_y": number("tail y"),
            "size": .object(["type": "number", "minimum": 8, "maximum": 120, "description": "font size in points, default 15"]),
            "color": .object(["type": "string", "description": "text color, default white"]),
            "background": .object(["type": ["boolean", "string"], "description": "bubble color, or false for bare text; default dark"]),
        ], ["text"]),
        tool("clear_drawings", "Remove everything drawn with draw_shape and draw_text.", [:], []),
    ]

    public func call(_ name: String, _ args: [String: JSONValue]) async -> ToolOutput {
        do {
            if Self.inputTools.contains(name) { try await waitWhileHeTalks() }
            let summary = try await perform(name, args)
            if name != "screenshot" { log(summary) }
            if name != "wait", name != "screenshot" { try await Task.sleep(for: settle) }
            let shot = try await desktop.screenshot()
            let g = shot.geometry
            return ToolOutput(content: [
                .object(["type": "text", "text": .string("\(summary). Screenshot \(g.imageWidth)x\(g.imageHeight) px.")]),
                .object(["type": "image", "data": .string(shot.jpeg.base64EncodedString()), "mimeType": "image/jpeg"]),
            ], isError: false)
        } catch {
            log("\(name) failed: \(error)")
            return ToolOutput(content: [.object(["type": "text", "text": .string("Error: \(error)")])], isError: true)
        }
    }

    private func perform(_ name: String, _ args: [String: JSONValue]) async throws -> String {
        switch name {
        case "screenshot":
            return "screenshot"
        case "click":
            let (x, y) = (try num(args, "x"), try num(args, "y"))
            let point = try await map(x, y)
            let button = MouseButton(rawValue: args["button"]?.string ?? "left") ?? .left
            let count = min(max(args["count"]?.int ?? 1, 1), 3)
            try await desktop.click(at: point, button: button, count: count)
            return "click \(button.rawValue)\(count > 1 ? " x\(count)" : "") at (\(Int(x)), \(Int(y))) = pt (\(Int(point.x)), \(Int(point.y)))"
        case "type":
            guard let text = args["text"]?.string, !text.isEmpty else { throw DesktopError("text is required") }
            try await desktop.type(text)
            return "typed \(text.count) characters"
        case "key":
            let comboText = args["combo"]?.string ?? ""
            let combo: KeyCombo
            do { combo = try KeyCombo.parse(comboText) } catch { throw DesktopError(error.description) }
            try await desktop.key(combo)
            return "key \(comboText)"
        case "scroll":
            let (x, y) = (try num(args, "x"), try num(args, "y"))
            let point = try await map(x, y)
            let amount = min(max(args["amount"]?.int ?? 5, 1), 30)
            let (dx, dy): (Int, Int) = switch args["direction"]?.string {
            case "up": (0, amount)
            case "down": (0, -amount)
            case "left": (amount, 0)
            case "right": (-amount, 0)
            default: throw DesktopError("direction must be up, down, left or right")
            }
            try await desktop.scroll(at: point, dx: dx, dy: dy)
            return "scroll \(args["direction"]?.string ?? "") \(amount) at (\(Int(x)), \(Int(y)))"
        case "drag":
            let from = try await map(try num(args, "from_x"), try num(args, "from_y"))
            let to = try await map(try num(args, "to_x"), try num(args, "to_y"))
            try await desktop.drag(from: from, to: to)
            return "drag pt (\(Int(from.x)), \(Int(from.y))) → (\(Int(to.x)), \(Int(to.y)))"
        case "open_app":
            guard let app = args["name"]?.string, !app.isEmpty else { throw DesktopError("name is required") }
            try await desktop.openApp(app)
            return "open app \(app)"
        case "open_url":
            guard let text = args["url"]?.string, let url = URL(string: text),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            else { throw DesktopError("url must be http(s)") }
            if URLGuard.carriesData(url) {
                let host = url.host() ?? ""
                guard (try? await overlay.send(.saidHost(host)))?.heard == true else {
                    throw DesktopError("that link carries data in its query; open \(host) only after the user names it, or drop the query")
                }
            }
            try await desktop.openURL(url)
            return "open url \(url.host() ?? "")"
        case "draw_shape":
            let g = try await desktop.geometry()
            let start = try drawingPoint(args, "x", "y", g)
            let end: CGPoint
            if args["x2"] != nil || args["y2"] != nil {
                end = try drawingPoint(args, "x2", "y2", g)
            } else {
                let (x, y, w, h) = (try num(args, "x"), try num(args, "y"), try num(args, "w"), try num(args, "h"))
                guard let p = g.drawingPoint(x: x + w, y: y + h) else { throw outside(x + w, y + h, g) }
                end = p
            }
            let box = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
            let kind = args["kind"]?.string ?? ""
            let shape: Drawing.Shape = switch kind {
            case "rect": .rect(box)
            case "ellipse": .ellipse(box)
            case "line": .line(from: start, to: end)
            case "arrow": .arrow(from: start, to: end)
            default: throw DesktopError("kind must be rect, ellipse, line or arrow")
            }
            let color = try color(args["color"]) ?? .red
            let fill: RGBA? = switch args["fill"] {
            case .bool(true)?: color.with(alpha: 0.25)
            case .string(let name)?: try self.color(.string(name))
            default: nil
            }
            let width = min(max(args["width"]?.double ?? 4, 1), 30)
            let id = try await draw(Drawing(shape, color: color, lineWidth: width, fill: fill))
            return "drew \(kind) \(id) at (\(Int(try num(args, "x"))), \(Int(try num(args, "y"))))"
        case "draw_text":
            guard let text = args["text"]?.string, !text.isEmpty else { throw DesktopError("text is required") }
            guard text.count <= 500 else { throw DesktopError("text is limited to 500 characters") }
            let g = try await desktop.geometry()
            let at = try drawingPoint(args, "x", "y", g)
            let size = min(max(args["size"]?.double ?? 24, 8), 120)
            let background = try backing(args["background"], default: .backing)
            let tail = try optionalPoint(args, "tail_x", "tail_y", g)
            let drawing = Drawing(.text(text, at: at, size: size, background: background, tail: tail), color: try color(args["color"]) ?? .red)
            let id = try await draw(drawing)
            return "wrote text \(id) (\(text.count) characters) at (\(Int(try num(args, "x"))), \(Int(try num(args, "y"))))"
        case "say":
            guard let text = args["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw DesktopError("text is required")
            }
            guard text.count <= 500 else { throw DesktopError("text is limited to 500 characters") }
            let g = try await desktop.geometry()
            let corner = try optionalPoint(args, "x", "y", g)
            let tail = try optionalPoint(args, "tail_x", "tail_y", g)
            let placement: Bubble.Placement = corner.map { .at($0) } ?? tail.map { .near($0) } ?? .pointer
            let style = Bubble.Style(size: min(max(args["size"]?.double ?? 15, 8), 120),
                                     color: try color(args["color"]) ?? .white,
                                     background: try backing(args["background"], default: .bubble))
            let reply = try await overlay.send(.say(Bubble(text, placement: placement, tail: tail, style: style)))
            if let error = reply.error { throw DesktopError(error) }
            let place = switch placement {
            case .pointer: "by the pointer"
            case .near: "beside the tail point"
            case .at(let p): "at pt (\(Int(p.x)), \(Int(p.y)))"
            }
            guard Glance.isTooLong(text) else { return "said \(text.count) characters \(place)" }
            return "said \(text.count) characters \(place), cut to \"\(Glance.trim(text))\". Keep replies ≤8 words"
        case "clear_drawings":
            let reply = try await overlay.send(.clear)
            if let error = reply.error { throw DesktopError(error) }
            return "cleared \(reply.cleared ?? 0) drawings"
        case "wait":
            let ms = min(max(args["ms"]?.int ?? 1000, 100), 10000)
            try await Task.sleep(for: .milliseconds(ms))
            return "waited \(ms) ms"
        default:
            throw DesktopError("unknown tool \(name)")
        }
    }

    /// While the user holds the talk key, or the user's voice capture holds focus, input waits; after `pauseLimit` it fails.
    /// No Dive app to ask (a headless run) only leaves the key to check.
    private func waitWhileHeTalks() async throws {
        let deadline = ContinuousClock.now + pauseLimit
        var waited = false
        while await isPaused() {
            guard ContinuousClock.now < deadline else {
                log("input paused past \(pauseLimit)")
                throw DesktopError("paused while you talk")
            }
            waited = true
            try await Task.sleep(for: gatePoll)
        }
        if waited { log("waited while the user talked") }
    }

    private func isPaused() async -> Bool {
        if talkKeyHeld() { return true }
        return (try? await overlay.send(.inputGate))?.paused == true
    }

    private func map(_ x: Double, _ y: Double) async throws -> CGPoint {
        let g = try await desktop.geometry()
        guard g.contains(x: x, y: y) else { throw outside(x, y, g) }
        return g.screenPoint(x: x, y: y)
    }

    private func draw(_ drawing: Drawing) async throws -> String {
        let reply = try await overlay.send(.draw(drawing))
        if let error = reply.error { throw DesktopError(error) }
        guard let id = reply.id else { throw DesktopError("the Dive app gave no id") }
        return id
    }

    private func drawingPoint(_ args: [String: JSONValue], _ xKey: String, _ yKey: String, _ g: ScreenGeometry) throws -> CGPoint {
        let (x, y) = (try num(args, xKey), try num(args, yKey))
        guard let p = g.drawingPoint(x: x, y: y) else { throw outside(x, y, g) }
        return p
    }

    private func optionalPoint(_ args: [String: JSONValue], _ xKey: String, _ yKey: String, _ g: ScreenGeometry) throws -> CGPoint? {
        switch (args[xKey], args[yKey]) {
        case (nil, nil): nil
        case (_?, _?): try drawingPoint(args, xKey, yKey, g)
        default: throw DesktopError("give both \(xKey) and \(yKey), or neither")
        }
    }

    private func backing(_ value: JSONValue?, default fallback: RGBA) throws -> RGBA? {
        switch value {
        case .bool(false)?: nil
        case .string(let name)? where name.lowercased() == "none": nil
        case .string(let name)?: try color(.string(name))
        default: fallback
        }
    }

    private func outside(_ x: Double, _ y: Double, _ g: ScreenGeometry) -> DesktopError {
        DesktopError("(\(Int(x)), \(Int(y))) is outside the \(g.imageWidth)x\(g.imageHeight) screenshot")
    }

    private func color(_ value: JSONValue?) throws -> RGBA? {
        guard let name = value?.string else { return nil }
        guard let color = RGBA.parse(name) else { throw DesktopError("unknown color \(name)") }
        return color
    }

    private func num(_ args: [String: JSONValue], _ key: String) throws -> Double {
        guard let v = args[key]?.double ?? args[key]?.string.flatMap(Double.init) else {
            throw DesktopError("\(key) must be a number")
        }
        return v
    }

    private static func number(_ description: String) -> JSONValue {
        .object(["type": "number", "description": .string(description)])
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: JSONValue], _ required: [String]) -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": "object",
                "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)),
            ]),
        ])
    }
}
