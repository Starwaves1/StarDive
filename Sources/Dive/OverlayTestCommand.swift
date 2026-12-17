import AppKit
import DiveCore

/// `dive overlay-test DIR [--size WxH] [--backdrop PNG] [--pointer X,Y]`: the app's overlay half with no windows on screen.
/// Writes DIR/pointer-reply.png and DIR/pointer-reply-corner.png (plain replies beside the pointer, then beside one
/// in the bottom-right corner) and DIR/listening-*.png (the push-to-talk pill), then listens on DIR/overlay.sock and writes DIR/NN-draw|clear|say.png after every request:
/// backdrop, drawings, the current reply and a cursor at the pointer.
@MainActor
enum OverlayTestCommand {
    static func run(_ args: [String]) -> Never {
        guard let dir = args.first else {
            print("usage: Dive overlay-test DIR [--size WxH] [--backdrop PNG] [--pointer X,Y]")
            exit(2)
        }
        let out = URL(fileURLWithPath: dir)
        let size = pair(value(args, "--size"), "x").map { CGSize(width: $0.x, height: $0.y) } ?? CGDisplayBounds(CGMainDisplayID()).size
        let pointer = pair(value(args, "--pointer"), ",") ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let backdrop = value(args, "--backdrop").flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let canvas = Canvas(size: size, backdrop: backdrop)

        NSApplication.shared.setActivationPolicy(.prohibited)
        let corner = CGPoint(x: size.width - 20, y: size.height - 20)
        for (name, p) in [("pointer-reply", pointer), ("pointer-reply-corner", corner)] {
            var replies = Replies()
            replies.say(Bubble("Opening Safari, then the bookmarks bar."), pointer: p, at: Date())
            canvas.write(drawings: [], reply: replies.current, pointer: p, to: out.appending(path: "\(name).png"))
        }
        let pills: [(String, Listener, String)] = [
            ("listening-wispr", .wispr, ""), ("listening-apple", .apple, ""),
            ("listening-wispr-pasted", .wispr, "open Safari and look up flights to Denver"),
        ]
        for (name, listener, text) in pills {
            let pill = PillView()
            pill.listener = listener
            pill.field.string = text
            let box = BubbleLayout.frame(PillView.size, placement: .pointer, pointer: pointer, screens: [CGRect(origin: .zero, size: size)])
            canvas.write(drawings: [], reply: nil, pointer: pointer, view: (pill, box), to: out.appending(path: "\(name).png"))
        }

        let state = State(canvas: canvas, pointer: pointer, out: out)
        let server: OverlayServer
        do {
            server = try OverlayServer(path: out.appending(path: "overlay.sock").path) { request in
                await MainActor.run { state.apply(request) }
            }
        } catch {
            print("\(error)")
            exit(1)
        }

        print("listening on \(out.appending(path: "overlay.sock").path)")
        fflush(stdout)
        withExtendedLifetime(server) { NSApplication.shared.run() }
        exit(0)
    }

    @MainActor
    final class State {
        let canvas: Canvas
        let pointer: CGPoint
        let out: URL
        var board = DrawingBoard()
        var replies = Replies()
        var step = 0

        init(canvas: Canvas, pointer: CGPoint, out: URL) {
            (self.canvas, self.pointer, self.out) = (canvas, pointer, out)
        }

        func apply(_ request: OverlayRequest) -> OverlayReply {
            let hooks = OverlayHooks(say: { self.replies.say($0, pointer: self.pointer, at: Date()) }, inputPaused: { false }, saidHost: { _ in false }, isLive: { true })
            let reply = board.apply(request, hooks)
            let kind: String
            switch request {
            case .draw: kind = "draw"
            case .clear: kind = "clear"
            case .say: kind = "say"
            case .inputGate, .saidHost: return reply
            }
            step += 1
            canvas.write(drawings: board.drawings, reply: replies.current, pointer: pointer,
                         to: out.appending(path: String(format: "%02d-%@.png", step, kind)))
            return reply
        }
    }

    @MainActor
    struct Canvas {
        let size: CGSize
        let backdrop: CGImage?

        func write(drawings: [Drawing], reply: Replies.Reply?, pointer: CGPoint, view: (NSView, CGRect)? = nil, to url: URL) {
            guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            if let backdrop { ctx.draw(backdrop, in: CGRect(origin: .zero, size: size)) }
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            OverlayRenderer.draw(drawings, in: ctx, origin: .zero)
            if let bubble = reply?.bubble {
                let (box, _) = OverlayRenderer.layout(bubble, pointer: pointer, screens: [CGRect(origin: .zero, size: size)])
                OverlayRenderer.draw(bubble, box: box, in: ctx, origin: .zero)
            }
            if let (view, box) = view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let image = rep.cgImage {
                    ctx.saveGState()
                    ctx.translateBy(x: box.minX, y: box.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(image, in: CGRect(origin: .zero, size: box.size))
                    ctx.restoreGState()
                }
            }
            cursor(at: pointer, ctx)
            guard let image = ctx.makeImage(), let png = try? OverlayRenderer.png(image) else { return }
            try? png.write(to: url)
        }

        private func cursor(at p: CGPoint, _ ctx: CGContext) {
            let outline: [(CGFloat, CGFloat)] = [(0, 0), (0, 17), (4, 13), (7, 20), (10, 19), (7, 12), (12, 12)]
            ctx.beginPath()
            ctx.addLines(between: outline.map { CGPoint(x: p.x + $0.0, y: p.y + $0.1) })
            ctx.closePath()
            ctx.setFillColor(.white)
            ctx.setStrokeColor(.black)
            ctx.setLineWidth(1)
            ctx.drawPath(using: .fillStroke)
        }
    }

    private static func pair(_ text: String?, _ separator: Character) -> CGPoint? {
        let parts = text?.split(separator: separator).compactMap { Double($0) } ?? []
        return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : nil
    }

    private static func value(_ args: [String], _ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}
