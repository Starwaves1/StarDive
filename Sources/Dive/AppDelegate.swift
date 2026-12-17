import AppKit
import Combine
import DiveCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: Controller!
    private var panel: DivePanel!
    private var statusItem: NSStatusItem!
    private var drawingWindows: DrawingWindows!
    private var replyWindow: ReplyWindow!
    private var watches: [AnyCancellable] = []
    private let lastReply = NSMenuItem(title: "No replies yet", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        var options = SessionOptions()
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--fake"), i + 1 < args.count { options.fakeFixture = args[i + 1] }

        drawingWindows = DrawingWindows()
        replyWindow = ReplyWindow()
        controller = Controller(options: options, drawings: DrawingOverlay { [weak self] in self?.drawingWindows.show($0) })
        panel = DivePanel(content: PanelView(controller: controller))
        controller.onNeedsAttention = { [weak self] in self?.showPanel() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = makeMenu()
        watches = [
            controller.$isListening.combineLatest(controller.$agentStatus).sink { [weak self] listening, agent in
                self?.updateIcon(listening ? .listening : agent)
            },
            controller.$conductor.map(\.replies.current).removeDuplicates().sink { [weak self] in self?.replyWindow.show($0) },
            controller.$conductor.compactMap(\.replies.last).removeDuplicates().sink { [weak self] in self?.showLastReply($0) },
        ]

        controller.start()
        if !controller.missingPermissions.isEmpty { showPanel() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }

    private func showPanel() {
        controller.refreshPermissions()
        panel.orderFrontRegardless()
    }

    private func updateIcon(_ status: Controller.Status) {
        let name = switch status {
        case .listening: "waveform"
        case .working: "bolt.fill"
        case .waitingForYou: "questionmark.bubble"
        default: "arrow.down.to.line"
        }
        statusItem.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Dive")
    }

    private func showLastReply(_ text: String) {
        let oneLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        lastReply.title = oneLine.count > 90 ? String(oneLine.prefix(89)) + "…" : oneLine
        lastReply.toolTip = text
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        lastReply.isEnabled = false
        menu.addItem(lastReply)
        menu.addItem(.separator())
        menu.addItem(item("Show Dive", #selector(menuShow)))
        menu.addItem(item("Stop", #selector(menuStop)))
        menu.addItem(.separator())
        menu.addItem(item("Open Debug Log", #selector(menuLog)))
        menu.addItem(.separator())
        menu.addItem(item("Quit Dive", #selector(menuQuit), key: "q"))
        return menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func menuShow() { showPanel() }
    @objc private func menuStop() { controller.stop() }
    @objc private func menuLog() { NSWorkspace.shared.open(DiveLog.directory.appending(path: "dive.log")) }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
