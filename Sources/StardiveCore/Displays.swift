import CoreGraphics
import Foundation

/// One display, in global top-left points (the main display's top-left is 0,0; others can be negative).
public struct DisplayInfo: Sendable, Equatable {
    public var id: UInt32
    public var name: String
    public var frame: CGRect
    /// Below the menu bar and beside the Dock.
    public var visibleFrame: CGRect
    public var scale: Double
    public var isMain: Bool

    public init(id: UInt32, name: String, frame: CGRect, visibleFrame: CGRect? = nil, scale: Double = 2, isMain: Bool = false) {
        (self.id, self.name, self.frame, self.scale, self.isMain) = (id, name, frame, scale, isMain)
        self.visibleFrame = visibleFrame ?? frame
    }
}

public struct WindowInfo: Sendable, Equatable {
    public var app: String
    public var pid: Int32
    public var title: String
    public var bounds: CGRect
    public var display: UInt32?
    public var fullscreen: Bool

    public init(app: String, pid: Int32, title: String, bounds: CGRect, display: UInt32? = nil, fullscreen: Bool = false) {
        (self.app, self.pid, self.title, self.bounds, self.display, self.fullscreen) = (app, pid, title, bounds, display, fullscreen)
    }
}

public enum DisplayChoice {
    /// The display holding most of `rect`.
    public static func holding(_ rect: CGRect, in displays: [DisplayInfo]) -> DisplayInfo? {
        let best = displays.max { area($0.frame.intersection(rect)) < area($1.frame.intersection(rect)) }
        guard let best, area(best.frame.intersection(rect)) > 0 else { return nil }
        return best
    }

    public static func holding(_ p: CGPoint, in displays: [DisplayInfo]) -> DisplayInfo? {
        displays.first { $0.frame.contains(p) }
    }

    /// Where Claude looks by default: the frontmost window's display, else the pointer's, else the main one.
    public static func `default`(frontWindow: CGRect?, pointer: CGPoint, in displays: [DisplayInfo]) -> DisplayInfo? {
        frontWindow.flatMap { holding($0, in: displays) } ?? holding(pointer, in: displays)
            ?? displays.first(where: \.isMain) ?? displays.first
    }

    /// A display named by id ("2"), name ("dell", case-insensitive, partial) or "main".
    public static func named(_ text: String, in displays: [DisplayInfo]) -> DisplayInfo? {
        let key = text.trimmingCharacters(in: .whitespaces).lowercased()
        if key == "main" { return displays.first(where: \.isMain) }
        if let id = UInt32(key), let hit = displays.first(where: { $0.id == id }) { return hit }
        return displays.first { $0.name.lowercased() == key } ?? displays.first { $0.name.lowercased().contains(key) }
    }

    /// A window of `size` centred in the display's visible frame, shrunk to fit.
    public static func centred(_ size: CGSize, on display: DisplayInfo) -> CGRect {
        let area = display.visibleFrame
        let fit = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        return CGRect(x: (area.midX - fit.width / 2).rounded(), y: (area.midY - fit.height / 2).rounded(), width: fit.width, height: fit.height)
    }

    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
}
