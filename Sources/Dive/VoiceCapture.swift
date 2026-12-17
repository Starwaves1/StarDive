import AppKit
import CoreAudio
import DiveCore

extension SpeechCapture: Transcriber {}

/// Wispr Flow through its public links only, opened without bringing Wispr forward.
struct WisprApp: WisprLink {
    var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier?.hasPrefix(CallDetector.wisprPrefix) == true }
    }

    func startHandsFree() { open("wispr-flow://start-hands-free") }
    func stopHandsFree() { open("wispr-flow://stop-hands-free") }

    private func open(_ link: String) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.open(URL(string: link)!, configuration: configuration)
    }
}

struct AppFocus: FocusTracker {
    func front() -> Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    func restore(_ pid: Int32) {
        guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid) else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }
}

/// CoreAudio's per-process view (macOS 14+): who is using audio input or output right now.
enum AudioProcesses {
    static func users() -> [AudioUser] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let pid = property(id, kAudioProcessPropertyPID, pid_t(0)) else { return nil }
            return AudioUser(pid: pid, bundleID: bundleID(id),
                             name: NSRunningApplication(processIdentifier: pid)?.localizedName ?? "",
                             input: property(id, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1,
                             output: property(id, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1)
        }
    }

    private static func property<T: FixedWidthInteger>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func bundleID(_ object: AudioObjectID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, let value else { return "" }
        return value.takeRetainedValue() as String
    }
}

/// The listening pill beside the pointer. For Wispr it is also the text field Wispr pastes into.
@MainActor
final class CaptureWindow: CapturePanel {
    private let panel = KeyPanel(contentRect: NSRect(origin: .zero, size: PillView.size), styleMask: .borderless, backing: .buffered, defer: false)
    let pill = PillView()

    init() {
        panel.title = Replies.listeningTitle
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = pill
    }

    func show(_ listener: Listener) {
        pill.listener = listener
        let box = BubbleLayout.frame(PillView.size, placement: .pointer, pointer: NSEvent.globalPointer,
                                     screens: NSScreen.screens.map(\.displayBounds))
        panel.setFrame(NSScreen.cocoaRect(box), display: true)
        panel.orderFrontRegardless()
    }

    func focus() {
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(pill.field)
    }

    var isKey: Bool { NSApp.isActive && panel.isKeyWindow && panel.firstResponder === pill.field }
    var text: String { pill.field.string }
    func clearText() { pill.field.string = "" }
    func hide() { panel.orderOut(nil) }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// "Listening…" with a tiny Wispr/Apple tag, drawn like a reply bubble.
final class PillView: NSView {
    static let size = CGSize(width: 260, height: 34)

    let field = PasteField()
    private let engineTag = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "Listening…")
    var listener: Listener = .apple { didSet { engineTag.stringValue = listener.rawValue } }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        let height = Self.size.height
        hint.font = .systemFont(ofSize: 14, weight: .semibold)
        hint.textColor = NSColor(white: 1, alpha: 0.75)
        hint.frame = NSRect(x: 30, y: (height - 18) / 2, width: 160, height: 18)
        engineTag.font = .systemFont(ofSize: 10, weight: .bold)
        engineTag.textColor = NSColor(white: 1, alpha: 0.55)
        engineTag.alignment = .right
        engineTag.frame = NSRect(x: Self.size.width - 62, y: (height - 13) / 2, width: 50, height: 13)
        field.frame = NSRect(x: 26, y: (height - 20) / 2, width: Self.size.width - 92, height: 20)
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 14, weight: .semibold)
        field.textColor = .white
        field.insertionPointColor = .white
        field.textContainer?.maximumNumberOfLines = 1
        field.textContainer?.lineBreakMode = .byTruncatingHead
        field.onChange = { [weak self] in self?.hint.isHidden = !($0.isEmpty) }
        [hint, field, engineTag].forEach(addSubview)
        listener = .apple
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(cgColor: RGBA.bubble.cgColor)?.setFill()
        body.fill()
        NSColor(white: 1, alpha: 0.35).setStroke()
        body.stroke()
        let dot = NSRect(x: 13, y: bounds.midY - 4, width: 8, height: 8)
        (listener == .wispr ? NSColor.systemGreen : NSColor.systemOrange).setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
}

/// Dive has no Edit menu, so Command-V (how Wispr pastes) is handled here.
final class PasteField: NSTextView {
    var onChange: (String) -> Void = { _ in }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers == "v" else { return super.performKeyEquivalent(with: event) }
        paste(nil)
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        onChange(string)
    }

    override var string: String {
        didSet { onChange(string) }
    }
}
