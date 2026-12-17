import CoreGraphics
import Foundation

public struct RGBA: Codable, Sendable, Equatable {
    public var r, g, b, a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        (self.r, self.g, self.b, self.a) = (r, g, b, a)
    }

    public static let red = RGBA(1, 0.17, 0.17)
    public static let white = RGBA(1, 1, 1)
    public static let backing = RGBA(1, 1, 1, 0.88)
    public static let bubble = RGBA(0.08, 0.08, 0.1, 0.86)

    static let named: [String: RGBA] = [
        "red": .red, "green": RGBA(0.1, 0.8, 0.25), "blue": RGBA(0.1, 0.45, 1), "yellow": RGBA(1, 0.85, 0),
        "orange": RGBA(1, 0.55, 0), "purple": RGBA(0.65, 0.3, 1), "pink": RGBA(1, 0.3, 0.7),
        "white": .white, "black": RGBA(0, 0, 0), "gray": RGBA(0.5, 0.5, 0.5),
    ]

    /// A color name from `named`, or "#rrggbb" / "#rrggbbaa".
    public static func parse(_ text: String) -> RGBA? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let color = named[text] { return color }
        guard text.hasPrefix("#"), [7, 9].contains(text.count), let v = UInt32(text.dropFirst(), radix: 16) else { return nil }
        let bytes = text.count == 7 ? [v >> 16, v >> 8, v, 255] : [v >> 24, v >> 16, v >> 8, v]
        let c = bytes.map { Double($0 & 0xFF) / 255 }
        return RGBA(c[0], c[1], c[2], c[3])
    }

    public func with(alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }

    public var isDark: Bool { 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.5 }

    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

/// One annotation in global screen points (top-left origin, like CGEvent).
public struct Drawing: Codable, Sendable, Equatable {
    public enum Shape: Codable, Sendable, Equatable {
        case rect(CGRect)
        case ellipse(CGRect)
        case line(from: CGPoint, to: CGPoint)
        case arrow(from: CGPoint, to: CGPoint)
        case text(String, at: CGPoint, size: Double, background: RGBA?, tail: CGPoint? = nil)
    }

    public var shape: Shape
    public var color: RGBA
    public var lineWidth: Double
    public var fill: RGBA?

    public init(_ shape: Shape, color: RGBA = .red, lineWidth: Double = 4, fill: RGBA? = nil) {
        self.shape = shape
        self.color = color
        self.lineWidth = lineWidth
        self.fill = fill
    }
}

public enum OverlayRequest: Codable, Sendable, Equatable {
    case draw(Drawing)
    case clear
    case say(Bubble)
    /// Asks whether Dive's input actions must wait (the user's voice capture holds focus).
    case inputGate
    /// Asks whether the user named this host aloud during the current task.
    case saidHost(String)
}

/// What the app answers for requests that aren't drawings.
public struct OverlayHooks {
    public var say: (Bubble) -> Void
    public var inputPaused: () -> Bool
    public var saidHost: (String) -> Bool
    /// A task's session is running. Drawings and replies arriving without one (say, just after Stop) are dropped.
    public var isLive: () -> Bool

    public init(say: @escaping (Bubble) -> Void, inputPaused: @escaping () -> Bool, saidHost: @escaping (String) -> Bool,
                isLive: @escaping () -> Bool) {
        (self.say, self.inputPaused, self.saidHost, self.isLive) = (say, inputPaused, saidHost, isLive)
    }
}

public struct OverlayReply: Codable, Sendable, Equatable {
    public var id: String?
    public var cleared: Int?
    public var said: Bool?
    public var paused: Bool?
    public var heard: Bool?
    public var error: String?

    public init(id: String? = nil, cleared: Int? = nil, said: Bool? = nil, paused: Bool? = nil, heard: Bool? = nil, error: String? = nil) {
        self.heard = heard
        self.id = id
        self.cleared = cleared
        self.said = said
        self.paused = paused
        self.error = error
    }
}

/// What is on screen right now, in drawing order.
public struct DrawingBoard: Sendable {
    public private(set) var items: [(id: String, drawing: Drawing)] = []
    private var nextID = 1

    public init() {}

    public var drawings: [Drawing] { items.map(\.drawing) }

    /// Drawings change the board; everything else is the app's to answer, since it lives with the task.
    public mutating func apply(_ request: OverlayRequest, _ hooks: OverlayHooks) -> OverlayReply {
        switch request {
        case .draw, .clear, .say:
            guard hooks.isLive() else { return OverlayReply(error: "No Dive task is running.") }
        case .inputGate, .saidHost:
            break
        }
        switch request {
        case .inputGate:
            return OverlayReply(paused: hooks.inputPaused())
        case .saidHost(let host):
            return OverlayReply(heard: hooks.saidHost(host))
        case .say(let bubble):
            hooks.say(bubble)
            return OverlayReply(said: true)
        case .draw(let drawing):
            let id = "d\(nextID)"
            nextID += 1
            items.append((id, drawing))
            return OverlayReply(id: id)
        case .clear:
            defer { items.removeAll() }
            return OverlayReply(cleared: items.count)
        }
    }
}
