import AppKit
import StardiveCore

/// Right Option = push-to-talk; Esc twice within `doubleTapWindow` = stop.
/// Events Stardive posted for the agent carry `stardiveEventTag` and are ignored.
@MainActor
final class KeyWatcher {
    static let escape: UInt16 = 53

    var talkKey = TalkKey.rightOption
    var onOpenSettings: () -> Void = {}
    var onTalkBegan: () -> Void = {}
    var onTalkEnded: () -> Void = {}
    var onDoubleEscape: () -> Void = {}
    /// The user's own mouse buttons, at global top-left points. Secure input doesn't hide these.
    var onMouse: (MouseStop.Event) -> Void = { _ in }
    var onPointerMoved: (CGPoint) -> Void = { _ in }
    var onCallToggle: () -> Void = {}
    var callHotkey: CallHotkey = .rightCommand
    private var callTaps = DoubleTap()

    private let doubleTapWindow: TimeInterval = 0.6
    private var monitors: [Any] = []
    private var talking = false
    private var lastEscape: TimeInterval = 0

    func start() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(global)
        }
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp,
                                                .otherMouseUp, .leftMouseDragged, .mouseMoved]
        if let mouse = NSEvent.addGlobalMonitorForEvents(matching: buttons, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouse(event) }
        }) {
            monitors.append(mouse)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func callEvent(_ event: NSEvent) -> DoubleTap.Event {
        guard event.type == .flagsChanged, let (code, mask) = callHotkey.key, event.keyCode == code else { return .other }
        return event.modifierFlags.rawValue & mask != 0 ? .down(event.timestamp) : .up(event.timestamp)
    }

    private func mouse(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != stardiveEventTag else { return }
        let p = event.cgEvent?.location ?? NSEvent.globalPointer
        if event.type != .mouseMoved { _ = callTaps.feed(.other) }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: onMouse(.down(p))
        case .leftMouseDragged: onMouse(.dragged(p))
        case .mouseMoved: onPointerMoved(p)
        default: onMouse(.up(p))
        }
    }

    private func handle(_ event: NSEvent) {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == stardiveEventTag { return }
        if callTaps.feed(callEvent(event)) { onCallToggle() }
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == ",", NSApp.keyWindow != nil {
            onOpenSettings()
        }
        let kind: TalkKey.EventKind? = switch event.type {
        case .flagsChanged: .flagsChanged
        case .keyDown where !event.isARepeat: .keyDown
        case .keyUp: .keyUp
        default: nil
        }
        if let kind, let edge = talkKey.edge(kind, keyCode: event.keyCode, flags: event.modifierFlags.rawValue) {
            let down = edge == .down
            if down, !talking {
                talking = true
                onTalkBegan()
            } else if !down, talking {
                talking = false
                onTalkEnded()
            }
            return
        }
        switch event.type {
        case .keyDown where event.keyCode == Self.escape && !event.isARepeat:
            if event.timestamp - lastEscape < doubleTapWindow {
                lastEscape = 0
                onDoubleEscape()
            } else {
                lastEscape = event.timestamp
            }
        default:
            break
        }
    }
}
