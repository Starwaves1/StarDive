import CoreGraphics
import Foundation

public enum MouseButton: String, Sendable, Hashable {
    case left, right, middle
}

public struct Screenshot: Sendable {
    public let jpeg: Data
    public let geometry: ScreenGeometry

    public init(jpeg: Data, geometry: ScreenGeometry) {
        self.jpeg = jpeg
        self.geometry = geometry
    }
}

/// Eyes and hands. Points are global screen points; the tool layer does the pixel mapping.
public protocol Desktop: Sendable {
    func geometry() async throws -> ScreenGeometry
    func screenshot() async throws -> Screenshot
    func click(at point: CGPoint, button: MouseButton, count: Int) async throws
    func type(_ text: String) async throws
    func key(_ combo: KeyCombo) async throws
    func scroll(at point: CGPoint, dx: Int, dy: Int) async throws
    func drag(from start: CGPoint, to end: CGPoint) async throws
    func openApp(_ name: String) async throws
    func openURL(_ url: URL) async throws
}

public struct DesktopError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Which mouse buttons to let go of after Dive stops: always left unless the user is physically holding it (a crash mid-drag
/// leaves it down where the system's state can't show it), and any other button only Dive's events hold.
public enum HeldInput {
    public static func release(physical: Set<MouseButton>, synthetic: Set<MouseButton>) -> [MouseButton] {
        [MouseButton.left, .right, .middle].filter { button in
            !physical.contains(button) && (button == .left || synthetic.contains(button))
        }
    }
}
