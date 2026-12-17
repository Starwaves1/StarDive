import AppKit
import DiveCore

/// Right Option = push-to-talk; Esc twice within `doubleTapWindow` = stop.
/// Events Dive posted for the agent carry `diveEventTag` and are ignored.
@MainActor
final class KeyWatcher {
    static let rightOption: UInt16 = 61
    static let escape: UInt16 = 53
    static let rightOptionDeviceMask: UInt = 0x40

    var onTalkBegan: () -> Void = {}
    var onTalkEnded: () -> Void = {}
    var onDoubleEscape: () -> Void = {}
    /// The user's own mouse buttons, at global top-left points. Secure input doesn't hide these.
    var onMouse: (MouseStop.Event) -> Void = { _ in }
    var onPointerMoved: (CGPoint) -> Void = { _ in }

    private let doubleTapWindow: TimeInterval = 0.6
    private var monitors: [Any] = []
    private var talking = false
    private var lastEscape: TimeInterval = 0

    func start() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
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

    private func mouse(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != diveEventTag else { return }
        let p = event.cgEvent?.location ?? NSEvent.globalPointer
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: onMouse(.down(p))
        case .leftMouseDragged: onMouse(.dragged(p))
        case .mouseMoved: onPointerMoved(p)
        default: onMouse(.up(p))
        }
    }

    private func handle(_ event: NSEvent) {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == diveEventTag { return }
        switch event.type {
        case .flagsChanged where event.keyCode == Self.rightOption:
            let down = event.modifierFlags.rawValue & Self.rightOptionDeviceMask != 0
            if down, !talking {
                talking = true
                onTalkBegan()
            } else if !down, talking {
                talking = false
                onTalkEnded()
            }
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
