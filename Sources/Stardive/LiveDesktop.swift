import AppKit
import CoreGraphics
import StardiveCore
import ScreenCaptureKit

/// The real displays: ScreenCaptureKit for eyes, CGEvent for hands, Accessibility for windows. Every posted event
/// carries `stardiveEventTag`. Screenshots leave out the reply windows of the Stardive app `stardivePID`; Claude's drawings stay in.
struct LiveDesktop: Desktop {
    let stardivePID: pid_t?
    let changes: ChangeWatcher

    init(stardivePID: pid_t?) {
        self.stardivePID = stardivePID
        changes = ChangeWatcher(stardivePID: stardivePID)
    }

    /// Only changes inside the frontmost window count, when it is on this display; elsewhere a call or a video may
    /// never stop moving.
    func settle(display: UInt32) async -> Settler.Outcome {
        let frame = CGDisplayBounds(display)
        var focus: Set<Int>?
        if let r = Self.frontWindow()?.bounds.intersection(frame), !r.isNull, !r.isEmpty {
            focus = DirtyCells.cells(in: [r.offsetBy(dx: -frame.minX, dy: -frame.minY)], source: frame.size)
        }
        let scale = Double(CGDisplayPixelsWide(display)) / max(frame.width, 1)
        return await changes.settle(display: display, focus: focus, points: frame.size, scale: scale)
    }

    func displays() -> [DisplayInfo] {
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        return NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            let v = screen.visibleFrame
            return DisplayInfo(id: id, name: screen.localizedName, frame: CGDisplayBounds(id),
                               visibleFrame: CGRect(x: v.minX, y: mainHeight - v.maxY, width: v.width, height: v.height),
                               scale: screen.backingScaleFactor, isMain: id == CGMainDisplayID())
        }
    }

    func defaultDisplay() throws -> DisplayInfo {
        let pointer = CGEvent(source: nil)?.location ?? .zero
        guard let display = DisplayChoice.default(frontWindow: Self.frontWindow()?.bounds, pointer: pointer, in: displays()) else {
            throw DesktopError("no displays found")
        }
        return display
    }

    func geometry(display: UInt32) -> ScreenGeometry {
        ScreenGeometry(display: CGDisplayBounds(display), maxImageWidth: Screenshot.maxWidth)
    }

    func screenshot(display id: UInt32) async throws -> Screenshot {
        let g = geometry(display: id)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw DesktopError("display \(id) not found (is Screen Recording allowed for Stardive?)")
        }
        let config = SCStreamConfiguration()
        config.width = g.imageWidth
        config.height = g.imageHeight
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: content.windows.filter {
                Replies.isHiddenFromClaude(title: $0.title, ownerPID: $0.owningApplication?.processID, stardivePID: stardivePID)
            }),
            configuration: config
        )
        return Screenshot(jpeg: try ImageEncoding.jpeg(image, width: g.imageWidth, height: g.imageHeight, quality: Screenshot.quality),
                          geometry: g, signature: FrameSignature(image, display: id))
    }

    func windows(app: String?) -> [WindowInfo] {
        let displays = displays()
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w -> WindowInfo? in
            guard w[kCGWindowLayer as String] as? Int == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width > 1, bounds.height > 1
            else { return nil }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if let app, owner.lowercased() != app.lowercased() { return nil }
            let title = w[kCGWindowName as String] as? String ?? ""
            let fullscreen = WindowAX.window(pid: pid, title: title).map(WindowAX.isFullscreen) ?? false
            return WindowInfo(app: owner, pid: pid, title: title, bounds: bounds,
                              display: DisplayChoice.holding(bounds, in: displays)?.id, fullscreen: fullscreen)
        }
    }

    func change(window app: String, title: String?, _ change: WindowChange) async throws -> WindowInfo {
        guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName?.lowercased() == app.lowercased() }) else {
            throw DesktopError("\(app) isn't running")
        }
        let pid = running.processIdentifier
        guard let window = WindowAX.window(pid: pid, title: title) else { throw DesktopError("no \(app) window found") }
        switch change {
        case .move(let to):
            if WindowAX.isFullscreen(window) {
                WindowAX.setFullscreen(window, false)
                try await Task.sleep(for: .seconds(1))
            }
            let frame = DisplayChoice.centred(WindowAX.frame(window)?.size ?? to.visibleFrame.size, on: to)
            WindowAX.setFrame(window, frame)
            try await Task.sleep(for: .milliseconds(300))
            if readBack(window, app: app, pid: pid).display != to.id,
               WindowAX.pressMenuItem(pid: pid, where: { $0.hasPrefix("Move to") && $0.localizedCaseInsensitiveContains(to.name) }) {
                try await Task.sleep(for: .milliseconds(600))
            }
            let now = readBack(window, app: app, pid: pid)
            guard now.display == to.id else { throw DesktopError("\(app) stayed on display \(now.display.map(String.init) ?? "?")") }
            return now
        case .fullscreen(let on):
            if !WindowAX.setFullscreen(window, on) {
                _ = WindowAX.pressMenuItem(pid: pid, where: { $0 == (on ? "Enter Full Screen" : "Exit Full Screen") })
            }
            try await Task.sleep(for: .milliseconds(1200))
            let now = readBack(window, app: app, pid: pid)
            guard now.fullscreen == on else { throw DesktopError("\(app) is \(now.fullscreen ? "still" : "not") full screen") }
            return now
        }
    }

    private func readBack(_ window: AXUIElement, app: String, pid: pid_t) -> WindowInfo {
        let frame = WindowAX.frame(window) ?? .zero
        return WindowInfo(app: app, pid: pid, title: WindowAX.title(window), bounds: frame,
                          display: DisplayChoice.holding(frame, in: displays())?.id, fullscreen: WindowAX.isFullscreen(window))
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
        event.setIntegerValueField(.eventSourceUserData, value: stardiveEventTag)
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
                event.setIntegerValueField(.eventSourceUserData, value: stardiveEventTag)
                event.post(tap: .cghidEventTap)
            }
        }
        let modifierKeys: [CGKeyCode] = [55, 54, 56, 60, 58, 61, 59, 62, 63]
        for key in modifierKeys where CGEventSource.keyState(.combinedSessionState, key: key) && !CGEventSource.keyState(.hidSystemState, key: key) {
            if let event = CGEvent(keyboardEventSource: privateSource(), virtualKey: key, keyDown: false) {
                event.flags = []
                event.setIntegerValueField(.eventSourceUserData, value: stardiveEventTag)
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

/// Reading and changing windows through Accessibility.
enum WindowAX {
    static func window(pid: pid_t, title: String?) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if let title, !title.isEmpty, let match = windows.first(where: { self.title($0) == title }) { return match }
        if let main = value(app, kAXMainWindowAttribute) { return (main as! AXUIElement) }
        return windows.first
    }

    static func title(_ element: AXUIElement) -> String { value(element, kAXTitleAttribute) as? String ?? "" }

    static func isFullscreen(_ window: AXUIElement) -> Bool { value(window, "AXFullScreen") as? Bool ?? false }

    @discardableResult
    static func setFullscreen(_ window: AXUIElement, _ on: Bool) -> Bool {
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, on as CFBoolean) == .success
    }

    static func frame(_ window: AXUIElement) -> CGRect? {
        guard let p = value(window, kAXPositionAttribute), let s = value(window, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &origin)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    static func setFrame(_ window: AXUIElement, _ frame: CGRect) {
        var origin = frame.origin, size = frame.size
        guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
    }

    /// Presses the first menu-bar item (two levels deep) whose title matches.
    static func pressMenuItem(pid: pid_t, where matches: (String) -> Bool) -> Bool {
        guard let bar = value(AXUIElementCreateApplication(pid), kAXMenuBarAttribute) else { return false }
        for top in children(bar as! AXUIElement) {
            for menu in children(top) {
                for item in children(menu) where matches(title(item)) {
                    return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }
}

/// Watches one display through a tiny ScreenCaptureKit stream. SCK delivers a `.complete` frame only when something
/// changed, with dirty rects saying where; no pixels are compared. The stream stays warm through a task, keeping the
/// last 2 s of dirty cells so animation can be told from an action's effect, and stops after a minute unused.
final class ChangeWatcher: NSObject, SCStreamOutput, @unchecked Sendable {
    static let idle: Duration = .seconds(60)

    private let lock = NSLock()
    private let stardivePID: pid_t?
    private let queue = DispatchQueue(label: "stardive.settle")
    private var capture: SCStream?
    private var display: UInt32?
    private var primed = false
    private var uses = 0
    private var points = CGSize(width: 1, height: 1)
    private var scale = 2.0
    private var history = AnimationHistory()
    private var settler: Settler?
    private var started = Date()
    /// The last dirty rects seen as delivered (for settle-bench to report their units); geometry only.
    private var sampleRects: [CGRect] = []
    private var lastError: String?
    /// Why the change stream couldn't start, if it couldn't.
    var failure: String? { lock.withLock { lastError } }
    var observedRects: [CGRect] { lock.withLock { sampleRects } }

    init(stardivePID: pid_t?) {
        self.stardivePID = stardivePID
    }

    func settle(display id: UInt32, focus: Set<Int>?, points: CGSize, scale: Double) async -> Settler.Outcome {
        do {
            try await watchRetrying(id)
        } catch {
            lock.withLock { lastError = "\(error)" }
            StardiveLog.shared.write("mcp", "settle stream unavailable, using the minimum wait: \(error)")
            try? await Task.sleep(for: .seconds(Settler.fallback))
            return .unavailable("\(error)")
        }
        let start = Date()
        lock.withLock {
            self.points = points
            self.scale = scale
            let before = history.actionStarted(at: start)
            settler = Settler(before: before, focus: focus)
            started = start
        }
        while true {
            let outcome = lock.withLock { settler?.outcome(at: Date().timeIntervalSince(start)) ?? .waiting }
            if outcome != .waiting {
                lock.withLock { settler = nil }
                stopWhenIdle()
                return outcome
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    /// A stream can fail to start once (a display reconfiguring, capture being re-approved); try again before giving up.
    private func watchRetrying(_ wanted: UInt32) async throws {
        do {
            try await watch(wanted)
        } catch {
            StardiveLog.shared.write("mcp", "settle stream didn't start, retrying: \(error)")
            await stop()
            try await Task.sleep(for: .milliseconds(300))
            try await watch(wanted)
        }
    }

    private func watch(_ wanted: UInt32) async throws {
        if lock.withLock({ display == wanted && capture != nil }) { return }
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let matching: [SCDisplay] = content.displays.filter { (candidate: SCDisplay) -> Bool in candidate.displayID == wanted }
        guard let target = matching.first else { throw DesktopError("no display \(wanted)") }
        let stardive = content.applications.filter { $0.processID == stardivePID }
        let config = SCStreamConfiguration()
        config.width = DirtyCells.columns
        config.height = DirtyCells.rows
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 3
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = false
        let stream = SCStream(filter: SCContentFilter(display: target, excludingApplications: stardive, exceptingWindows: []),
                              configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        lock.withLock {
            capture = stream
            display = wanted
            primed = false
            history.clear()
        }
        do {
            try await stream.startCapture()
        } catch {
            lock.withLock {
                capture = nil
                display = nil
            }
            throw error
        }
    }

    private func stopWhenIdle() {
        let ticket = lock.withLock { () -> Int in
            uses += 1
            return uses
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.idle)
            guard let self, lock.withLock({ uses == ticket }) else { return }
            await stop()
        }
    }

    private func stop() async {
        let old = lock.withLock { () -> SCStream? in
            defer { capture = nil; display = nil }
            return capture
        }
        try? await old?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
        else { return }
        let rects = (attachments.first?[.dirtyRects] as? [NSDictionary])?.compactMap { CGRect(dictionaryRepresentation: $0) }
        let now = Date()
        lock.withLock {
            if let rects { sampleRects = Array((sampleRects + rects).suffix(500)) }
            guard primed else {
                primed = true
                return
            }
            let cells = rects.map { DirtyCells.cells($0, display: points, scale: scale) }
            guard settler != nil else { return history.record(cells, at: now) }
            let t = now.timeIntervalSince(started)
            if let cells { settler?.frame(cells, at: t) } else { settler?.changed(at: t) }
        }
    }
}
