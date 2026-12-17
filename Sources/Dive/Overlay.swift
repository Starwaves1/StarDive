import AppKit
import DiveCore

/// Claude's drawings and placed replies, received from `dive mcp` over the overlay socket.
@MainActor
final class DrawingOverlay {
    private var board = DrawingBoard()
    private var server: OverlayServer?
    private let show: ([Drawing]) -> Void
    var onSay: (Bubble) -> Void = { _ in }
    var inputPaused: () -> Bool = { false }
    var saidHost: (String) -> Bool = { _ in false }
    var isLive: () -> Bool = { false }
    private let log: (String) -> Void = { DiveLog.shared.write("app", $0) }

    init(show: @escaping ([Drawing]) -> Void) {
        self.show = show
    }

    var isEmpty: Bool { board.items.isEmpty }

    func listen(at path: String = OverlaySocket.defaultPath) {
        do {
            server = try OverlayServer(path: path) { [weak self] request in
                await MainActor.run { self?.apply(request) ?? OverlayReply(error: "Dive is shutting down") }
            }
        } catch {
            log("overlay: \(error)")
        }
    }

    @discardableResult
    func apply(_ request: OverlayRequest) -> OverlayReply {
        let reply = board.apply(request, OverlayHooks(say: onSay, inputPaused: inputPaused, saidHost: saidHost, isLive: isLive))
        if case .draw = request { show(board.drawings) }
        if case .clear = request { show(board.drawings) }
        return reply
    }

    func clear() {
        guard !isEmpty else { return }
        _ = board.apply(.clear, OverlayHooks(say: { _ in }, inputPaused: { false }, saidHost: { _ in false }, isLive: { true }))
        show(board.drawings)
    }
}

/// One click-through window per display. Visible to screen capture, so Claude and screen shares see the drawings.
@MainActor
final class DrawingWindows {
    private var windows: [NSWindow] = []
    private var drawings: [Drawing] = []
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    private func screensChanged() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        show(drawings)
    }

    func show(_ drawings: [Drawing]) {
        self.drawings = drawings
        if windows.isEmpty, !drawings.isEmpty {
            windows = NSScreen.screens.map { screen in
                let window = OverlayWindow.make(frame: screen.frame, title: "Dive Drawings")
                window.contentView = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), origin: screen.displayBounds.origin)
                return window
            }
        }
        for window in windows {
            (window.contentView as? OverlayView)?.drawings = drawings
            if drawings.isEmpty { window.orderOut(nil) } else { window.orderFrontRegardless() }
        }
    }
}

final class OverlayView: NSView {
    let origin: CGPoint
    var drawings: [Drawing] = [] { didSet { needsDisplay = true } }

    init(frame: NSRect, origin: CGPoint) {
        self.origin = origin
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        OverlayRenderer.draw(drawings, in: ctx, origin: origin)
    }

    func png() -> Data? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}

@MainActor
enum OverlayWindow {
    static func make(frame: NSRect, title: String) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.title = title
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return window
    }
}

extension NSScreen {
    /// This screen in global top-left points, as CGEvent and the drawings use.
    var displayBounds: CGRect {
        let id = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        return CGDisplayBounds(id)
    }
}

/// The current reply as a small bubble window. Left out of Claude's screenshots by title.
@MainActor
final class ReplyWindow {
    private let window = OverlayWindow.make(frame: .zero, title: Replies.windowTitle)
    private let view = ReplyView()
    private var shown: Bubble?

    init() {
        window.contentView = view
        window.alphaValue = 0
    }

    func show(_ reply: Replies.Reply?) {
        guard reply?.bubble != shown else { return }
        shown = reply?.bubble
        guard let bubble = reply?.bubble else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; window.animator().alphaValue = 0 }) { [window] in
                MainActor.assumeIsolated { if window.alphaValue == 0 { window.orderOut(nil) } }
            }
            return
        }
        let screens = NSScreen.screens.map(\.displayBounds)
        let (box, bounds) = OverlayRenderer.layout(bubble, pointer: NSEvent.globalPointer, screens: screens)
        view.set(bubble, box: box, origin: bounds.origin)
        window.setFrame(NSScreen.cocoaRect(bounds), display: true)
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; window.animator().alphaValue = 1 }
    }
}

final class ReplyView: NSView {
    private var bubble: Bubble?
    private var box = CGRect.zero
    private var origin = CGPoint.zero

    override var isFlipped: Bool { true }

    func set(_ bubble: Bubble, box: CGRect, origin: CGPoint) {
        (self.bubble, self.box, self.origin) = (bubble, box, origin)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let bubble, let ctx = NSGraphicsContext.current?.cgContext else { return }
        OverlayRenderer.draw(bubble, box: box, in: ctx, origin: origin)
    }
}

extension NSEvent {
    /// The pointer in global top-left points, as CGEvent and the drawings use.
    static var globalPointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }
}

extension NSScreen {
    /// A global top-left rect in Cocoa's bottom-left coordinates.
    static func cocoaRect(_ r: CGRect) -> NSRect {
        let primaryHeight = screens.first?.frame.height ?? r.maxY
        return NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}
