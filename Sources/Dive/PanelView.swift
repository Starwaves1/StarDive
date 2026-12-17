import AppKit
import SwiftUI

struct PanelView: View {
    @ObservedObject var controller: Controller

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if controller.missingPermissions.isEmpty {
                Text("Hold right ⌥ and say what you want. Dive answers next to the pointer.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else {
                setup
            }
            footer
        }
        .padding(14)
        .frame(width: 360, height: 340)
    }

    private var header: some View {
        HStack {
            Text("Dive").font(.headline)
            Spacer()
            Text(statusText)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(statusColor.opacity(0.18), in: Capsule())
                .foregroundStyle(statusColor)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dive needs a few permissions, once:").font(.callout)
            ForEach(Permission.allCases) { p in
                HStack {
                    Image(systemName: p.isGranted ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(p.isGranted ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.rawValue)
                        Text(p.why).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !p.isGranted { Button("Allow…") { p.request() } }
                }
            }
            Button("Check again") { controller.refreshPermissions() }
            Spacer()
        }
    }

    private var footer: some View {
        HStack {
            Text("Esc Esc stops").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive) { controller.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .disabled([.ready, .stopped].contains(controller.status))
        }
    }

    private var statusText: String {
        switch controller.status {
        case .ready: "Ready"
        case .listening: "Listening"
        case .working: "Working"
        case .waitingForYou: "Your turn"
        case .stopped: "Stopped"
        }
    }

    private var statusColor: Color {
        switch controller.status {
        case .ready: .secondary
        case .listening: .blue
        case .working: .green
        case .waitingForYou: .purple
        case .stopped: .red
        }
    }
}

final class DivePanel: NSPanel {
    init(content: some View) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 340),
            styleMask: [.nonactivatingPanel, .titled, .closable, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        title = "Dive"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = NSHostingView(rootView: content)
        placeTopRight()
    }

    private func placeTopRight() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        setFrameOrigin(NSPoint(x: screen.maxX - frame.width - 16, y: screen.maxY - frame.height - 16))
    }
}
