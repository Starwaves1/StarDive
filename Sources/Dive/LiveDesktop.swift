import AppKit
import CoreGraphics
import DiveCore
import ScreenCaptureKit

/// The real main display: ScreenCaptureKit for eyes, CGEvent for hands. Every posted event carries `diveEventTag`.
/// Screenshots leave out the reply windows of the Dive app `divePID`; Claude's drawings stay in.
struct LiveDesktop: Desktop {
    let divePID: pid_t?

    func geometry() -> ScreenGeometry {
        ScreenGeometry(display: CGDisplayBounds(CGMainDisplayID()))
    }

    func screenshot() async throws -> Screenshot {
        let g = geometry()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
            throw DesktopError("main display not found (is Screen Recording allowed for Dive?)")
        }
        let config = SCStreamConfiguration()
        config.width = g.imageWidth
        config.height = g.imageHeight
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: content.windows.filter {
                Replies.isHiddenFromClaude(title: $0.title, ownerPID: $0.owningApplication?.processID, divePID: divePID)
            }),
            configuration: config
        )
        return Screenshot(jpeg: try ImageEncoding.jpeg(image, width: g.imageWidth, height: g.imageHeight), geometry: g)
    }

    func click(at point: CGPoint, button: MouseButton, count: Int) async throws {
        let (down, up, cgButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        try post(mouse: .mouseMoved, at: point, button: cgButton)
        try await Task.sleep(for: .milliseconds(60))
        for n in 1...count {
            try post(mouse: down, at: point, button: cgButton, clickState: n)
            try post(mouse: up, at: point, button: cgButton, clickState: n)
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    func type(_ text: String) async throws {
        for char in text {
            if char == "\n" || char == "\r" {
                try await key(KeyCombo(keyCode: 36))
                continue
            }
            let units = Array(String(char).utf16)
            for isDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: privateSource(), virtualKey: 0, keyDown: isDown) else {
                    throw DesktopError("cannot create key event")
                }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                tagAndPost(event)
            }
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    func key(_ combo: KeyCombo) async throws {
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: privateSource(), virtualKey: combo.keyCode, keyDown: isDown) else {
                throw DesktopError("cannot create key event")
            }
            event.flags = combo.flags
            tagAndPost(event)
        }
    }

    func scroll(at point: CGPoint, dx: Int, dy: Int) async throws {
        try post(mouse: .mouseMoved, at: point, button: .left)
        try await Task.sleep(for: .milliseconds(40))
        guard let event = CGEvent(scrollWheelEvent2Source: privateSource(), units: .line, wheelCount: 2,
                                  wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)
        else { throw DesktopError("cannot create scroll event") }
        event.location = point
        tagAndPost(event)
    }

    func drag(from start: CGPoint, to end: CGPoint) async throws {
        try post(mouse: .mouseMoved, at: start, button: .left)
        try await Task.sleep(for: .milliseconds(60))
        try post(mouse: .leftMouseDown, at: start, button: .left)
        defer { try? post(mouse: .leftMouseUp, at: end, button: .left) }
        for step in 1...12 {
            let t = Double(step) / 12
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            try post(mouse: .leftMouseDragged, at: p, button: .left)
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    func openApp(_ name: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", name]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DesktopError("no app named \(name)") }
        try await Task.sleep(for: .milliseconds(800))
    }

    /// The frontmost normal window: its owner and global top-left bounds.
    static func frontWindow() -> (pid: pid_t, bounds: CGRect)? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.width > 1, bounds.height > 1
            else { continue }
            return (pid, bounds)
        }
        return nil
    }

    func openURL(_ url: URL) async throws {
        guard NSWorkspace.shared.open(url) else { throw DesktopError("could not open url") }
        try await Task.sleep(for: .milliseconds(800))
    }

    private func post(mouse type: CGEventType, at point: CGPoint, button: CGMouseButton, clickState: Int = 1) throws {
        guard let event = CGEvent(mouseEventSource: privateSource(), mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            throw DesktopError("cannot create mouse event")
        }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        event.flags = []
        tagAndPost(event)
    }

    private func tagAndPost(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: diveEventTag)
        event.post(tap: .cghidEventTap)
    }
}

/// Lets go of any mouse button or modifier that synthetic events left down. Physically held keys are left alone.
enum InputReset {
    static func releaseHeld() {
        let buttons: [MouseButton: (CGMouseButton, CGEventType)] = [
            .left: (.left, .leftMouseUp), .right: (.right, .rightMouseUp), .middle: (.center, .otherMouseUp),
        ]
        let physical = Set(buttons.filter { CGEventSource.buttonState(.hidSystemState, button: $0.value.0) }.keys)
        let synthetic = Set(buttons.filter { syntheticallyHeld(button: $0.value.0) }.keys)
        let location = CGEvent(source: nil)?.location ?? .zero
        for button in HeldInput.release(physical: physical, synthetic: synthetic) {
            guard let (cgButton, upType) = buttons[button] else { continue }
            if let event = CGEvent(mouseEventSource: privateSource(), mouseType: upType, mouseCursorPosition: location, mouseButton: cgButton) {
                event.setIntegerValueField(.eventSourceUserData, value: diveEventTag)
                event.post(tap: .cghidEventTap)
            }
        }
        let modifierKeys: [CGKeyCode] = [55, 54, 56, 60, 58, 61, 59, 62, 63]
        for key in modifierKeys where CGEventSource.keyState(.combinedSessionState, key: key) && !CGEventSource.keyState(.hidSystemState, key: key) {
            if let event = CGEvent(keyboardEventSource: privateSource(), virtualKey: key, keyDown: false) {
                event.flags = []
                event.setIntegerValueField(.eventSourceUserData, value: diveEventTag)
                event.post(tap: .cghidEventTap)
            }
        }
    }

    private static func syntheticallyHeld(button: CGMouseButton) -> Bool {
        CGEventSource.buttonState(.combinedSessionState, button: button) && !CGEventSource.buttonState(.hidSystemState, button: button)
    }
}

/// A source whose modifier state is its own, so keys the user is physically holding (right ⌥ while talking) never merge in.
func privateSource() -> CGEventSource? {
    CGEventSource(stateID: .privateState)
}
