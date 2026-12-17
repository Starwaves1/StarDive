import CoreGraphics
import Foundation

public enum MouseButton: String, Sendable, Hashable {
    case left, right, middle
}

public struct Screenshot: Sendable {
    public let jpeg: Data
    public let geometry: ScreenGeometry
    public let signature: FrameSignature?

    public init(jpeg: Data, geometry: ScreenGeometry, signature: FrameSignature? = nil) {
        self.jpeg = jpeg
        self.geometry = geometry
        self.signature = signature
    }

    /// Frames sent to Claude: at most 1024 px wide, JPEG quality 0.6.
    public static let maxWidth = 1024
    public static let quality = 0.6
}

public enum WindowChange: Sendable, Equatable {
    case move(to: DisplayInfo)
    case fullscreen(Bool)
}

/// Eyes and hands. Points are global screen points; the tool layer does the pixel mapping.
public protocol Desktop: Sendable {
    func displays() async throws -> [DisplayInfo]
    /// The display holding the frontmost window, else the pointer's.
    func defaultDisplay() async throws -> DisplayInfo
    func geometry(display: UInt32) async throws -> ScreenGeometry
    func screenshot(display: UInt32) async throws -> Screenshot
    func windows(app: String?) async throws -> [WindowInfo]
    /// Waits for the display to stop changing after an action.
    func settle(display: UInt32) async -> Settler.Outcome
    /// Changes a window and returns it as read back afterwards.
    func change(window app: String, title: String?, _ change: WindowChange) async throws -> WindowInfo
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

/// Which mouse buttons to let go of after Stardive stops: always left unless the user is physically holding it (a crash mid-drag
/// leaves it down where the system's state can't show it), and any other button only Stardive's events hold.
public enum HeldInput {
    public static func release(physical: Set<MouseButton>, synthetic: Set<MouseButton>) -> [MouseButton] {
        [MouseButton.left, .right, .middle].filter { button in
            !physical.contains(button) && (button == .left || synthetic.contains(button))
        }
    }
}
